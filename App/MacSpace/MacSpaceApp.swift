import SwiftUI

/// Not the entry point: that is `MacSpaceMain` in TestHost.swift, which runs this app or the inert test host.
struct MacSpaceApp: App {
    /// One for the whole app: every window's scans judge against the same apps index, built once.
    @State private var safety = SafetyEnvironmentProvider()
    /// The language choice of the Settings window, read once: what it was at launch is what runs.
    @State private var language = LanguageSetting(store: DefaultsLanguageStore(
        defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "com.massilp.macspace"))

    /// The check for a new version (#105): one for the app, asked once at launch.
    @State private var updates = UpdateModel.live()
    /// Full Disk Access (#109): one for the app, so its sheet is answered once for every window.
    @State private var access = AccessModel(store: DefaultsAccessStore(defaults: .standard))

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(safety)
                .environment(access)
                .task { UpdateNotice.atLaunch(updates) }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            // The View menu's show/hide inspector item and its ⌃⌘I shortcut.
            InspectorCommands()
            GoCommands()
            ScanCommands()
            UpdateCommands(updates: updates)
        }

        Settings {
            SettingsView(language: language, access: access, updates: updates)
        }
    }
}

/// "MacSpace › Controlla aggiornamenti…" (#105): opens Settings, where the answer shows, and asks.
struct UpdateCommands: Commands {
    let updates: UpdateModel
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Controlla aggiornamenti…") {
                openSettings()
                Task { await updates.checkNow() }
            }
            .disabled(updates.current == nil)
        }
    }
}

/// "Vai › Cartella superiore" (⌘↑), as in Finder; it acts on the key window's scan.
struct GoCommands: Commands {
    @FocusedValue(\.goUp) private var goUp

    var body: some Commands {
        CommandMenu("Vai") {
            Button("Cartella superiore") { goUp?() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(goUp == nil)
        }
    }
}

/// Going up a level in one window's scan, published by the key window only while it can: below the
/// root, and with no sheet up. A value, so the menu's enabled state follows it without depending on
/// Observation inside `Commands`.
struct GoUpAction: Equatable {
    let model: ScanModel

    @MainActor func callAsFunction() { model.goUp() }

    static func == (lhs: GoUpAction, rhs: GoUpAction) -> Bool { lhs.model === rhs.model }
}

/// "Archivio › Analisi completa": the key window's target scanned again in full, its snapshot
/// (if one is shown) staying on screen until the scan ends. Then "Mostra nel Finder" (⌘⇧R, #47):
/// the key window's selection, or the folder it shows; and "Anteprima" (⌘Y, #52) on the selection.
struct ScanCommands: Commands {
    @FocusedValue(\.fullScan) private var fullScan
    @FocusedValue(\.revealInFinder) private var reveal
    @FocusedValue(\.preview) private var preview

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Analisi completa") { fullScan?() }
                .disabled(fullScan == nil)
            Divider()
            Button("Mostra nel Finder") { reveal?() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(reveal == nil)
            Button("Anteprima") { preview?() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(preview == nil)
        }
    }
}

/// Showing one window's selection, or the folder it shows, in the Finder; published by the key
/// window while a scan is shown and no sheet is up (see `GoUpAction`).
/// "Anteprima" (⌘Y, #52) on the key window's selection; published while it has a selection and no
/// sheet is up.
struct PreviewAction: Equatable {
    let model: ScanModel

    @MainActor func callAsFunction() { model.previewSelection() }

    static func == (lhs: PreviewAction, rhs: PreviewAction) -> Bool { lhs.model === rhs.model }
}

struct RevealAction: Equatable {
    let model: ScanModel

    @MainActor func callAsFunction() { model.revealSelectionOrCenter() }

    static func == (lhs: RevealAction, rhs: RevealAction) -> Bool { lhs.model === rhs.model }
}

/// A full scan of one window's target, published by the key window while it can start one (see
/// `GoUpAction`); the installed apps are indexed again, as for "Analizza".
struct FullScanAction: Equatable {
    let model: ScanModel
    let safety: SafetyEnvironmentProvider
    let target: ScanTarget

    @MainActor func callAsFunction() {
        safety.rebuildApps()
        model.fullScan(target)
    }

    static func == (lhs: FullScanAction, rhs: FullScanAction) -> Bool {
        lhs.model === rhs.model && lhs.safety === rhs.safety && lhs.target == rhs.target
    }
}

extension FocusedValues {
    /// The key window's way up a level; nil while it has none.
    @Entry var goUp: GoUpAction?
    /// The key window's full scan; nil while it cannot start one.
    @Entry var fullScan: FullScanAction?
    /// The key window's "Mostra nel Finder"; nil while it has no scan or a sheet is up.
    @Entry var revealInFinder: RevealAction?
    /// The key window's "Anteprima"; nil without a selection or while a sheet is up.
    @Entry var preview: PreviewAction?
}
