import AppKit
import MacSpaceCore
import QuickLook
import SwiftUI

struct ContentView: View {
    @State private var model = ScanModel()
    /// What to scan; the last one used, across launches (`lastTargetKey`).
    @State private var target: ScanTarget = Self.rememberedFolder().map { .folder($0.url) } ?? .startupDisk
    /// The folder picked with "Scegli cartella…" and its display name, resolved once.
    @State private var chosenFolder: (url: URL, name: String)? = Self.rememberedFolder()
    @State private var choosingFolder = false
    /// Mounted volumes the user can browse (external disks and the like), read off the main actor
    /// (a slow network share would stall it) whenever `volumesRevision` moves: at launch, and as
    /// volumes come, go and are renamed.
    @State private var volumes: [MountedVolume] = []
    @State private var volumesRevision = 0
    /// The next target change is the app's own (a volume ejected or renamed): it starts no scan.
    @State private var switchingQuietly = false
    @State private var showOnboarding = false
    @State private var showHistory = false
    /// The inspector's tab, kept here so hiding and showing the inspector keeps it.
    @State private var inspectorTab = SidebarView.Tab.items
    /// Whether the inspector shows in this window. A new window starts with the last choice made in
    /// any window, kept across launches (`lastInspectorShown`; window restoration is off whenever
    /// "Close windows when quitting an app" is on, the system default).
    @State private var inspectorShown = UserDefaults.standard.object(forKey: Self.inspectorShownKey) as? Bool ?? true
    @AppStorage(Self.inspectorShownKey) private var lastInspectorShown = true
    private static let inspectorShownKey = "inspectorShown"
    /// The path row's widest facts beside its narrowest path, measured (`BreadcrumbView.Narrowest`,
    /// `PathRowFacts.Widest`); until the first measurement, the value measured with the system font.
    @State private var pathRowNeed = WindowLayout.measuredPathRowNeed
    /// Shared by every window (`MacSpaceApp`); starts itself once, on the first window.
    @Environment(SafetyEnvironmentProvider.self) private var safety
    @AppStorage(ColorMode.storageKey) private var colorMode: ColorMode = .deletable
    @AppStorage(ChartKind.storageKey) private var chart: ChartKind = .sunburst
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The chart's opacity while a navigation has not landed.
    static let waitingOpacity = 0.6

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Wide enough for the path row's widest facts beside the narrowest path, whatever the
            // inspector's width (the window's minimum adds the inspector's); without the inspector,
            // also for the toolbar, which then spans the content alone.
            .frame(minWidth: max(pathRowNeed + 2 * WindowLayout.windowMargin,
                                 inspectorShown ? 0 : WindowLayout.minToolbarWidth),
                   minHeight: WindowLayout.minContentHeight)
            .background {
                HStack(spacing: WindowLayout.pathRowSpacing) {
                    BreadcrumbView.Narrowest()
                    HStack(spacing: WindowLayout.inlineSpacing) {
                        WaitSlot(active: false)
                        PathRowFacts.Widest()
                    }
                }
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pathRowNeed = ceil($0) }
            }
            // One surface from the window's top edge down: the toolbar floats over it, no band.
            .containerBackground(FusionPalette.background(scheme), for: .window)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .inspector(isPresented: $inspectorShown) {
                SidebarView(model: model, colorMode: colorMode, tab: $inspectorTab)
                    .inspectorColumnWidth(min: WindowLayout.inspectorMinWidth, ideal: WindowLayout.inspectorIdealWidth,
                                          max: WindowLayout.inspectorMaxWidth)
            }
            .focusedSceneValue(\.goUp, canGoUp ? GoUpAction(model: model) : nil)
            .focusedSceneValue(\.fullScan, canFullScan ? FullScanAction(model: model, safety: safety, target: target) : nil)
            .focusedSceneValue(\.revealInFinder, canReveal ? RevealAction(model: model) : nil)
            .modifier(QuickLookPanel(model: model, enabled: canReveal))
            .background {
                // ⌘[ also goes up a level, as in Finder (⌘↑ is "Vai › Cartella superiore").
                Button { model.goUp() } label: { EmptyView() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!canGoUp)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .goesUpOnMouseBack(model: model)
            .onChange(of: inspectorShown) { lastInspectorShown = inspectorShown }
            // A click on "altri" shows its items in the list (#55).
            .onChange(of: model.inspectorRequest) {
                inspectorTab = .items
                inspectorShown = true
            }
            .onChange(of: chart, initial: true) {
                // Only relays out the current folder: a running scan carries on.
                model.chart = chart
            }
            .onChange(of: safety.revision, initial: true) {
                model.updateEnvironment(safety.environment)
            }
            .task { safety.start() }
            .task(id: volumesRevision) {
                let read = await Task.detached(priority: .userInitiated) { MountedVolume.read() }.value
                guard !Task.isCancelled else { return }
                volumes = read
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                volumesRevision += 1
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) {
                volumeUnmounted($0)
                volumesRevision += 1
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didRenameVolumeNotification)) {
                volumeRenamed($0)
                volumesRevision += 1
            }
            .task {
                // The last target reopens from its snapshot, refreshed out of sight; without one,
                // the window waits for "Analizza" as on a first launch.
                forgetMissingFolder()
                model.open(target, scanIfMissing: false)
            }
            .navigationTitle(Text(verbatim: model.breadcrumb.last?.name ?? "MacSpace"))
            .toolbar(removing: .title)
            .toolbar { toolbar }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result {
                    // "/" is the startup disk, which has its own entry.
                    if TargetMenu.isStartupDisk(url.path(percentEncoded: false)) {
                        target = .startupDisk
                        return
                    }
                    // Resolved here, once: the toolbar reads the name on every progress update.
                    chosenFolder = (url, ScanModel.root(of: .folder(url)).name)
                    target = .folder(url)
                }
            }
            .onChange(of: target) {
                Self.remember(target)
                // Its snapshot shows at once and refreshes; without one, picking another target
                // mid-scan replaces the running scan, else nothing starts. A switch the app made
                // itself (a volume ejected or renamed) starts nothing.
                let running = !switchingQuietly && (model.isScanning || model.update != nil)
                switchingQuietly = false
                if running { safety.rebuildApps() }
                model.open(target, scanIfMissing: running)
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView(dismiss: { showOnboarding = false })
            }
            .sheet(isPresented: localCopySheetShown) {
                if let copies = model.pendingLocalCopy {
                    LocalCopySheet(model: model, copies: copies) { model.pendingLocalCopy = nil }
                }
            }
            .sheet(isPresented: trashSheetShown) {
                TrashSheet(model: model)
            }
            .onAppear { showOnboarding = !FullDiskAccess.isGranted }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if FullDiskAccess.isGranted { showOnboarding = false }
            }
    }

    /// Whether the status already shows a spinner of its own (a chosen folder's scan, whose total is
    /// unknown): the wait slot then stays empty rather than add a second one.
    private var statusShowsSpinner: Bool {
        let estimated = model.disk.map { $0.used > 0 } ?? false
        return switch model.update {
        case .refresh: true
        case .fullScan: !estimated
        case nil: model.isScanning && !estimated
        }
    }

    /// "Archivio › Analisi completa" acts on this window: not while it scans, nor with a sheet up.
    private var canFullScan: Bool {
        !model.isScanning && model.update == nil && model.pendingTrash == nil && model.trashReport == nil
            && !showOnboarding && !choosingFolder
    }

    /// "Archivio › Mostra nel Finder" acts on this window: a scan is shown and no sheet is up.
    private var canReveal: Bool {
        model.hasScan && model.pendingTrash == nil && model.trashReport == nil && model.pendingLocalCopy == nil
            && !showOnboarding && !choosingFolder
    }

    /// Below the scan root, with no sheet up (the Trash confirmation or its result, the onboarding,
    /// the folder picker): what the mouse's back button also requires.
    private var canGoUp: Bool {
        model.breadcrumb.count > 1 && model.pendingTrash == nil && model.trashReport == nil
            && !showOnboarding && !choosingFolder
    }

    /// Before any scan, one empty state; from the moment a scan starts, the path row, the chart and
    /// the legend row, at fixed places.
    @ViewBuilder
    private var content: some View {
        if model.hasScan {
            VStack(spacing: WindowLayout.gap) {
                HStack(spacing: WindowLayout.pathRowSpacing) {
                    BreadcrumbView(model: model)
                    // Never cut: the path gives way first.
                    // The spinner comes first, so the facts end flush with the chart's trailing edge.
                    HStack(spacing: WindowLayout.inlineSpacing) {
                        WaitSlot(active: model.isWaiting && !statusShowsSpinner)
                        PathRowFacts(model: model, showsTotal: model.shownChart == .treemap)
                    }
                    .layoutPriority(1)
                }
                .frame(height: WindowLayout.rowHeight)
                // The path's text, not its hover highlight, lines up with the chart's edge.
                .padding(.leading, -WindowLayout.chromeBleed)
                Group {
                    // What last landed, not the picked kind: a chart switch keeps the old chart up
                    // until the new one's data arrives.
                    switch model.shownChart {
                    case .sunburst: SunburstView(model: model, colorMode: colorMode)
                    case .treemap: TreemapView(model: model, colorMode: colorMode)
                    }
                }
                .reportsChartSize(to: model)
                // Work the user asked for is under way: the chart on screen stays (a click on it
                // would act on a stale layout, so it takes none) but dims.
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    $0.opacity(model.isWaiting ? Self.waitingOpacity : 1)
                }
                .allowsHitTesting(!model.isWaiting)
                ChartLegend(model: model, mode: colorMode)
            }
            .padding(WindowLayout.windowMargin)
        } else {
            ContentUnavailableView {
                Label("Nessuna analisi", systemImage: "internaldrive")
            } description: {
                Text("Scegli cosa analizzare e premi Analizza")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Picker(selection: $target) {
                    Text(verbatim: ScanModel.startupDiskName).tag(ScanTarget.startupDisk)
                    if let chosenFolder {
                        Text(verbatim: chosenFolder.name).tag(ScanTarget.folder(chosenFolder.url))
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                // The chosen volume shows once, above, as the chosen folder.
                let listed = TargetMenu.volumes(volumes, chosen: chosenFolder?.url.path(percentEncoded: false))
                if !listed.isEmpty {
                    Section("Volumi") {
                        ForEach(listed, id: \.path) { volume in
                            Button {
                                let url = URL(filePath: volume.path, directoryHint: .isDirectory)
                                chosenFolder = (url, volume.name)
                                target = .folder(url)
                            } label: {
                                Label(volume.name, systemImage: "externaldrive")
                            }
                        }
                    }
                }
                Divider()
                Button("Scegli cartella…") { choosingFolder = true }
            } label: {
                Label(Self.shortened(targetName), systemImage: targetIcon)
                    .labelStyle(.titleAndIcon)
            }
            .help(Text(verbatim: targetName))
        }
        ToolbarItem(placement: .status) {
            ChartKindPicker(selection: $chart)
                .fixedSize()
                .help(Text("Vista"))
        }
        ToolbarItem(placement: .status) {
            Menu {
                Picker("Colori", selection: $colorMode) {
                    ForEach(ColorMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Colori", systemImage: "paintpalette")
            }
            .help(Text("Colori"))
        }
        ToolbarItem(placement: .primaryAction) {
            if !model.history.isEmpty {
                Button("Cronologia", systemImage: "clock.arrow.circlepath") { showHistory.toggle() }
                    .help(Text("Elementi spostati nel Cestino in questa sessione"))
                    .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                        HistoryPopover(entries: model.history)
                    }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if model.isScanning || model.update != nil {
                Button("Interrompi", systemImage: "stop.fill") { model.cancel() }
                    .labelStyle(.titleAndIcon)
            } else {
                Button("Analizza", systemImage: "play.fill") { startScan() }
                    .labelStyle(.titleAndIcon)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Pannello", systemImage: "sidebar.trailing") { inspectorShown.toggle() }
                .help(Text("Mostra o nasconde il pannello"))
                .accessibilityValue(inspectorShown ? Text("Mostrato") : Text("Nascosto"))
        }
    }

    /// Scans `target`; the installed apps are indexed again meanwhile (apps installed or removed
    /// since launch), keeping the previous index until the new one lands.
    /// With a snapshot of it on screen, refreshes it (only what changed since).
    private func startScan() {
        safety.rebuildApps()
        model.open(target, scanIfMissing: true)
    }

    /// The chosen folder's path, the target's (nil: the startup disk) and the shown tree's root
    /// (nil: none), as `TargetMenu.afterUnmount` / `afterRename` take them.
    private var heldPaths: (chosen: String?, target: String?, shown: String?) {
        let target: String? = if case let .folder(url) = target { url.path(percentEncoded: false) } else { nil }
        return (chosenFolder?.url.path(percentEncoded: false), target, model.hasScan ? model.shownRootPath : nil)
    }

    /// A volume was ejected: it leaves the menu at once. A tree shown of it goes (its work stops
    /// first, so no scan starts), the chosen folder on it goes, and a target on it falls back to the
    /// startup disk, as at launch when the remembered folder is missing. Its snapshot stays, for
    /// when the volume comes back.
    private func volumeUnmounted(_ note: Notification) {
        let held = heldPaths
        let change = TargetMenu.afterUnmount(note.userInfo ?? [:], chosen: held.chosen, target: held.target,
                                             shown: held.shown, volumes: volumes)
        volumes = change.volumes
        if change.shown == .drop { model.clear() }
        if change.chosen == .drop { chosenFolder = nil }
        if change.target == .drop {
            switchingQuietly = true
            target = .startupDisk
        }
    }

    /// A volume was renamed: its entry takes the new path and name at once, and the chosen folder
    /// on it moves along with its snapshot (re-keyed off the main actor), then the target, so the
    /// snapshot shows under the new paths and refreshes. A tree shown of it whose snapshot cannot
    /// follow goes: its paths are dead.
    private func volumeRenamed(_ note: Notification) {
        let held = heldPaths
        let change = TargetMenu.afterRename(note.userInfo ?? [:], chosen: held.chosen, target: held.target,
                                            shown: held.shown, volumes: volumes)
        volumes = change.volumes
        let movesShown = change.shown != .keep
        guard case let .move(from, to) = change.chosen, let chosen = chosenFolder else {
            if movesShown { model.clear() }
            return
        }
        let movesTarget = change.target != .keep
        // Its work reads dead paths.
        if movesShown { model.cancel() }
        let url = URL(filePath: to, directoryHint: .isDirectory)
        let (rootPath, rootName) = ScanModel.root(of: .folder(url))
        Task {
            let moved = await Task.detached(priority: .userInitiated) {
                SnapshotFolder.standard.moveFolder(from: from, to: rootPath, rootName: rootName)
            }.value
            // Another folder was chosen meanwhile.
            guard chosenFolder?.url == chosen.url else { return }
            if movesShown, !moved || !movesTarget { model.clear() }
            chosenFolder = (url, rootName)
            if movesTarget {
                switchingQuietly = true
                target = .folder(url)
            }
        }
    }

    /// Where the last target is remembered: "startupDisk", or a folder's path.
    private static let lastTargetKey = "lastScanTarget"

    /// The remembered folder, when the last target was one that still exists.
    private static func rememberedFolder() -> (url: URL, name: String)? {
        guard let path = UserDefaults.standard.string(forKey: lastTargetKey), path != "startupDisk",
              !TargetMenu.isStartupDisk(path), FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return (url, ScanModel.root(of: .folder(url)).name)
    }

    private static func remember(_ target: ScanTarget) {
        let value = switch target {
        case .startupDisk: "startupDisk"
        case .folder: ScanModel.root(of: target).path
        }
        UserDefaults.standard.set(value, forKey: lastTargetKey)
    }

    /// The remembered folder is gone: its snapshot goes too, and the startup disk is remembered.
    private func forgetMissingFolder() {
        guard let path = UserDefaults.standard.string(forKey: Self.lastTargetKey), path != "startupDisk",
              !FileManager.default.fileExists(atPath: path) else { return }
        SnapshotFolder.standard.forgetFolder()
        Self.remember(.startupDisk)
    }

    /// Up while the Trash confirmation or its result shows; closing it (never during a move)
    /// drops both.
    /// Up while the local-copy sheet shows; closing it (never while it works) drops it.
    private var localCopySheetShown: Binding<Bool> {
        Binding {
            model.pendingLocalCopy != nil
        } set: { shown in
            guard !shown, !model.isTrashing else { return }
            model.pendingLocalCopy = nil
        }
    }

    private var trashSheetShown: Binding<Bool> {
        Binding {
            model.pendingTrash != nil || model.trashReport != nil
        } set: { shown in
            guard !shown, !model.isTrashing else { return }
            model.pendingTrash = nil
            model.trashReport = nil
        }
    }

    /// Longest target name the toolbar shows; longer ones lose their middle, so the toolbar fits
    /// at the window's minimum whatever folder was chosen. The help tag has the full name.
    static let targetNameLimit = 24

    /// `name` with its middle replaced by "…" when longer than `targetNameLimit` characters.
    static func shortened(_ name: String) -> String {
        guard name.count > targetNameLimit else { return name }
        let keep = targetNameLimit - 1
        return String(name.prefix(keep - keep / 2)) + "…" + String(name.suffix(keep / 2))
    }

    /// The toolbar's icon: the startup disk's, a volume's for a volume's root, else a folder's.
    private var targetIcon: String {
        let chosen: String? = if case let .folder(url) = target { url.path(percentEncoded: false) } else { nil }
        return switch TargetMenu.icon(chosen: chosen, volumes: volumes) {
        case .startupDisk: "internaldrive"
        case .volume: "externaldrive"
        case .folder: "folder"
        }
    }

    /// The target's name after resolving links, as the chart root shows it.
    private var targetName: String {
        switch target {
        case .startupDisk: ScanModel.startupDiskName
        case .folder: chosenFolder?.name ?? ""
        }
    }
}

/// Tells the model the chart area's size, whichever chart is on screen, so the treemap is laid out
/// for the current size even when the window was resized while the sunburst showed. Resizing
/// relays out only once the size has held for `resizeDebounce`; the first report is immediate.
private struct ChartSizeReporter: ViewModifier {
    let model: ScanModel
    @State private var size: CGSize?
    @State private var reported = false

    static let resizeDebounce: Duration = .milliseconds(100)

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .task(id: size) {
                guard let size else { return }
                if reported {
                    try? await Task.sleep(for: Self.resizeDebounce)
                    guard !Task.isCancelled else { return }
                }
                reported = true
                if model.chartSize != size { model.chartSize = size }
            }
    }
}

private extension View {
    func reportsChartSize(to model: ScanModel) -> some View { modifier(ChartSizeReporter(model: model)) }
}

private extension View {
    /// The mouse's back button (button 3) goes up a level, as in Finder.
    func goesUpOnMouseBack(model: ScanModel) -> some View { modifier(MouseBackGoesUp(model: model)) }
}

/// Watches the mouse's back button while the window's content is on screen. Only clicks in this
/// window count, and none while a sheet (the Trash confirmation, the folder picker) is up.
private struct MouseBackGoesUp: ViewModifier {
    let model: ScanModel
    @State private var window = WindowReference()
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .background(WindowReader(reference: window))
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [window, model] event in
                    // Local monitors run on the main thread.
                    let handled = MainActor.assumeIsolated {
                        guard event.buttonNumber == 3, let own = window.window, event.window === own,
                              own.attachedSheet == nil, model.breadcrumb.count > 1
                        else { return false }
                        model.goUp()
                        return true
                    }
                    return handled ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

/// The window a view is in, once it is in one.
@MainActor
private final class WindowReference {
    weak var window: NSWindow?
}

private struct WindowReader: NSViewRepresentable {
    let reference: WindowReference

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.reference = reference
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var reference: WindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}

private struct OnboardingView: View {
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(.quaternary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Serve l'accesso completo al disco")
                        .font(.title3.weight(.semibold))
                    Text("Per vedere tutto lo spazio, MacSpace deve poter leggere anche le cartelle di sistema e la Libreria. Puoi analizzare anche senza: le cartelle non leggibili saranno segnate.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Privacy e sicurezza › Accesso completo al disco › MacSpace", systemImage: "gearshape")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            HStack {
                Spacer()
                Button("Continua senza", action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Apri Impostazioni di Sistema") { FullDiskAccess.openSettings() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 500)
    }
}

/// The path row's trailing side: the scan's state and, in the treemap (which has no center to show
/// them in), the current folder's total and, at the root of a finished startup-disk scan, the
/// disk's used space: "<totale> · <N file…> · Disco: <usato> occupati".
///
/// The scan's state: while scanning, an estimated progress bar against the disk's used space (a
/// spinner for a chosen folder, whose total is unknown) and "Analisi in corso… <file> · <byte>";
/// once done, at the root only, "<N> file" (it describes the whole scan, not a subfolder); after a
/// cancel, "Analisi interrotta · <N> file" at every level, since everything shown is partial. The
/// unreadable folders follow the count. Reads the progress itself, so the content view is not
/// re-evaluated on every progress update.
struct PathRowFacts: View {
    let model: ScanModel
    let showsTotal: Bool

    var body: some View {
        let atRoot = model.breadcrumb.count == 1
        // While a scan runs at the root, its bytes are the folder's total: no second figure.
        let total = showsTotal && !(model.isScanning && atRoot) ? model.breadcrumb.last?.size : nil
        PathRowFactsContent(total: total, state: state(atRoot: atRoot), disk: showsTotal ? model.diskAtRoot : nil,
                            volume: showsTotal ? model.volumeDetails : nil)
    }

    private func state(atRoot: Bool) -> PathRowFactsContent.State? {
        // A snapshot, or a scanned tree being brought up to date behind the screen.
        if let date = model.shownSnapshotDate ?? (model.update != nil ? model.shownScanDate : nil) {
            return .snapshot(date: date, update: model.update, progress: model.updateProgress, estimate: model.disk)
        }
        return switch model.phase {
        case .idle: nil
        case let .scanning(progress): .scanning(progress, estimate: model.disk)
        case let .done(summary) where summary.wasCancelled:
            .cancelled(files: summary.files, unreadable: summary.unreadable, partlyRead: summary.partlyRead)
        case let .done(summary): atRoot
            ? .finished(files: summary.files, unreadable: summary.unreadable, partlyRead: summary.partlyRead) : nil
        }
    }

    /// The widest facts the row can show, hidden, for the window's minimum: a subfolder's total with
    /// a scan's progress, a cancel, and a startup disk's root with its disk line, each with the
    /// widest figures.
    struct Widest: View {
        var body: some View {
            let total: UInt64 = 888_880_000_000
            let disk = DiskUsage(used: 888_880_000_000, capacity: 999_990_000_000)
            ZStack {
                PathRowFactsContent(total: total, state: .scanning(
                    ScanProgress(filesSeen: 8_888_888, bytesSeen: total, directoriesPending: 1), estimate: disk),
                    disk: nil)
                PathRowFactsContent(total: total, state: .cancelled(files: 8_888_888, unreadable: 88_888,
                                                                         partlyRead: 88_888), disk: nil)
                PathRowFactsContent(total: total, state: .finished(files: 8_888_888, unreadable: 88_888,
                                                                        partlyRead: 88_888), disk: disk)
                // "28 set, 22:22": the widest day and month names in Italian are short.
                PathRowFactsContent(total: total, state: .snapshot(
                    date: Date(timeIntervalSince1970: 1_790_000_000), update: .fullScan,
                    progress: ScanProgress(filesSeen: 1, bytesSeen: total, directoriesPending: 1), estimate: disk),
                    disk: nil)
            }
            .fixedSize()
        }
    }
}

/// `PathRowFacts`' content, from plain values.
struct PathRowFactsContent: View {
    enum State {
        /// `estimate`: the disk whose used space the progress is estimated against (nil: a folder).
        case scanning(ScanProgress, estimate: DiskUsage?)
        case cancelled(files: Int, unreadable: Int, partlyRead: Int)
        case finished(files: Int, unreadable: Int, partlyRead: Int)
        /// A snapshot from an earlier launch, taken at `date`, with the scan replacing it, if any:
        /// its progress for the startup disk's bar (`estimate`) during a full scan.
        case snapshot(date: Date, update: ScanModel.Update?, progress: ScanProgress?, estimate: DiskUsage?)
    }

    let total: UInt64?
    let state: State?
    let disk: DiskUsage?
    /// The volume the disk figure opens the details of (`VolumePopover`); nil: plain text.
    var volume: VolumeDetails? = nil
    @State private var volumeShown = false
    @State private var diskHovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let progressWidth: CGFloat = 120

    var body: some View {
        HStack(spacing: WindowLayout.inlineSpacing) {
            if let total {
                Text(verbatim: Formatters.bytes(total))
                    .fontWeight(.semibold)
                    .foregroundStyle(FusionPalette.primaryText(scheme))
                    .help(disk.map { Text(verbatim: $0.explanation(scanned: total)) } ?? Text(verbatim: ""))
                    .accessibilityLabel(Text(verbatim: disk.map {
                        Formatters.bytes(total) + ". " + $0.explanation(scanned: total)
                    } ?? Formatters.bytes(total)))
            }
            if let state {
                if total != nil { separator }
                status(state)
            }
            if let disk, let total {
                separator
                if let volume {
                    Button { volumeShown = true } label: {
                        Text(verbatim: disk.line)
                            .underline(diskHovered)
                            .foregroundStyle(FusionPalette.secondaryText(scheme))
                    }
                    .buttonStyle(.plain)
                    .onHover { diskHovered = $0 }
                    .help(Text("Dettagli del volume"))
                    .accessibilityLabel(Text("Dettagli del volume"))
                    .popover(isPresented: $volumeShown, arrowEdge: .bottom) { VolumePopover(details: volume) }
                } else {
                    Text(verbatim: disk.line)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                        .help(Text(verbatim: disk.explanation(scanned: total)))
                        // Spoken with the total.
                        .accessibilityHidden(true)
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    private var separator: some View {
        Text(verbatim: "·")
            .foregroundStyle(FusionPalette.secondaryText(scheme))
            .accessibilityHidden(true)
    }

    /// One VoiceOver element, with the words the toolbar status had.
    @ViewBuilder
    private func status(_ state: State) -> some View {
        Group {
            switch state {
            case let .scanning(progress, estimate):
                HStack(spacing: WindowLayout.gap) {
                    // The estimate needs the disk's used space; a chosen folder's total is unknown.
                    if let estimate, estimate.used > 0 {
                        let fraction = estimate.progress(bytesSeen: progress.bytesSeen)
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .frame(width: Self.progressWidth)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: fraction)
                            .accessibilityLabel(Text("Avanzamento stimato"))
                            .accessibilityValue(Text("circa \(Int((fraction * 100).rounded()))%"))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    ZStack(alignment: .leading) {
                        // The widest line it is likely to reach, hidden: the width holds while the
                        // numbers grow, so the row never shifts.
                        Self.line(files: 8_888_888, bytes: Formatters.bytes(888_880_000_000)).hidden()
                        CountingText(UInt64(progress.filesSeen)) {
                            Self.line(files: Int($0), bytes: Formatters.bytes(progress.bytesSeen))
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: progress.filesSeen)
                    }
                }
            case let .cancelled(files, unreadable, partlyRead):
                HStack(spacing: WindowLayout.inlineSpacing) {
                    Image(systemName: "pause.circle")
                        .accessibilityHidden(true)
                    Text(verbatim: Self.withCoverage(
                        String(localized: "Analisi interrotta · \(Formatters.count(files)) file"), unreadable, partlyRead))
                }
            case let .finished(files, unreadable, partlyRead):
                Text(verbatim: Self.withCoverage(String(localized: "\(Formatters.count(files)) file"), unreadable,
                                                 partlyRead))
            case let .snapshot(date, update, progress, estimate):
                HStack(spacing: WindowLayout.gap) {
                    if update == .fullScan, let estimate, estimate.used > 0 {
                        let fraction = estimate.progress(bytesSeen: progress?.bytesSeen ?? 0)
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .frame(width: Self.progressWidth)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: fraction)
                            .accessibilityLabel(Text("Avanzamento stimato"))
                            .accessibilityValue(Text("circa \(Int((fraction * 100).rounded()))%"))
                    } else if update != nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Self.snapshotLine(date: date, update: update)
                }
            }
        }
        .foregroundStyle(FusionPalette.secondaryText(scheme))
        .accessibilityElement(children: .combine)
    }

    /// "Aggiornato a <data e ora>", then what is replacing it.
    private static func snapshotLine(date: Date, update: ScanModel.Update?) -> Text {
        let when = date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return switch update {
        case .refresh: Text("Aggiornato a \(when) · Aggiornamento in corso…")
        case .fullScan: Text("Aggiornato a \(when) · Analisi completa in corso…")
        case nil: Text("Aggiornato a \(when)")
        }
    }

    /// "Analisi in corso… <files> file · <bytes>".
    private static func line(files: Int, bytes: String) -> Text {
        Text("Analisi in corso… \(Formatters.count(files)) file · \(bytes)")
    }

    /// `line`, then " · N cartelle non leggibili" when the scan could not read some folders and
    /// " · N lette in parte" when it read some only in part ("cartelle" moves to the second when it
    /// stands alone), so the count never reads as the whole disk. Each part only when above 0.
    private static func withCoverage(_ line: String, _ unreadable: Int, _ partlyRead: Int) -> String {
        // Separate strings rather than a catalog plural: the count is formatted like the file count.
        var result = line
        if unreadable > 0 {
            result += " · " + (unreadable == 1
                ? String(localized: "1 cartella non leggibile")
                : String(localized: "\(Formatters.count(unreadable)) cartelle non leggibili"))
        }
        if partlyRead > 0 {
            let part = switch (unreadable > 0, partlyRead == 1) {
            case (true, true): String(localized: "1 letta in parte")
            case (true, false): String(localized: "\(Formatters.count(partlyRead)) lette in parte")
            case (false, true): String(localized: "1 cartella letta in parte")
            case (false, false): String(localized: "\(Formatters.count(partlyRead)) cartelle lette in parte")
            }
            result += " · " + part
        }
        return result
    }
}

/// The path row's last place: a small spinner while a navigation is under way, in a slot of its own
/// size whether or not it shows, so nothing in the row shifts when it comes and goes.
struct WaitSlot: View {
    let active: Bool

    static let size: CGFloat = 16

    var body: some View {
        ZStack {
            if active {
                ProgressView()
                    .controlSize(.small)
                    // The chart's label says it.
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.size, height: Self.size)
    }
}

/// "Anteprima" (#52): the standard Quick Look panel, its arrows moving between the items, and
/// "Archivio › Anteprima" published while the selection is not empty and `enabled`.
private struct QuickLookPanel: ViewModifier {
    @Bindable var model: ScanModel
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.preview, enabled && !model.selection.isEmpty ? PreviewAction(model: model) : nil)
            .quickLookPreview($model.previewShown, in: model.previewItems)
    }
}
