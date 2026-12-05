import AppKit
import MacSpaceCore

/// The notice of a new version (#104, #105), shown once the launch's check has found one: alerts
/// of the app's, not of a window, so they show once however many windows are open.
@MainActor
enum UpdateNotice {
    private static var started = false

    /// Starts the launch's check and, when a notice is owed, its alerts. Once in a run, and not
    /// tied to the window that asked: closing that window ends nothing.
    static func atLaunch(_ updates: UpdateModel) {
        guard !started else { return }
        started = true
        Task { await run(updates) }
    }

    private static func run(_ updates: UpdateModel) async {
        await updates.checkAtLaunch()
        guard let version = updates.notice, let current = updates.current else { return }
        // Not over a sheet that is up as the app opens (the Full Disk Access one): after it.
        await sheetsEnded()
        guard updates.notice == version else { return }
        let answer = await ask(new: version, current: current, installs: updates.canInstall)
        updates.answer(answer)
        guard answer == .update, updates.canInstall else { return }
        await updates.install()
        switch updates.state {
        case let .ready(ready):
            if await askRelaunch(ready) { updates.relaunchToInstall() }
            // The swap itself may fail.
            if case let .installFailed(_, failure) = updates.state, await tell(failure) { updates.openDownloadPage() }
        case let .installFailed(_, failure):
            if await tell(failure) { updates.openDownloadPage() }
        default:
            break
        }
    }

    private static func ask(new: AppVersion, current: AppVersion, installs: Bool) async -> UpdateModel.Answer {
        let alert = NSAlert()
        alert.messageText = String(localized: "È disponibile MacSpace \(new.text)")
        alert.informativeText = installs
            ? String(localized: "Stai usando la versione \(current.text). MacSpace scarica la nuova, ne controlla la firma e la installa al riavvio.")
            : String(localized: "Stai usando la versione \(current.text). La nuova si scarica dalla pagina di MacSpace su GitHub e si installa a mano, come la prima volta.")
        alert.addButton(withTitle: installs ? String(localized: "Aggiorna") : String(localized: "Scarica"))
        alert.addButton(withTitle: String(localized: "Più tardi")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Salta questa versione"))
        switch await modal(alert) {
        case .alertFirstButtonReturn: return .update
        case .alertThirdButtonReturn: return .skip
        default: return .later
        }
    }

    /// Whether to relaunch now.
    private static func askRelaunch(_ version: AppVersion) async -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "MacSpace \(version.text) è pronto")
        alert.informativeText = String(localized: "Riavvia MacSpace per installarlo. Dopo l'aggiornamento va dato di nuovo l'accesso completo al disco.")
        alert.addButton(withTitle: String(localized: "Riavvia ora"))
        alert.addButton(withTitle: String(localized: "Più tardi")).keyEquivalent = "\u{1b}"
        return await modal(alert) == .alertFirstButtonReturn
    }

    /// Whether to open the download page.
    private static func tell(_ failure: UpdateFailure) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Aggiornamento non riuscito")
        alert.informativeText = UpdateText.reason(failure)
        alert.addButton(withTitle: String(localized: "Apri la pagina di download"))
        alert.addButton(withTitle: String(localized: "OK")).keyEquivalent = "\u{1b}"
        return await modal(alert) == .alertFirstButtonReturn
    }

    /// Runs `alert` as the app's modal alert. Started from the run loop, not from inside this
    /// task: a modal loop started within a job of the main actor would hold every other job of
    /// the main actor (the scan opening behind the alert) until the alert is answered.
    private static func modal(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { continuation.resume(returning: alert.runModal()) }
            }
        }
    }

    /// Returns once no window of the app has a sheet up.
    private static func sheetsEnded() async {
        while NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            for await _ in NotificationCenter.default.notifications(named: NSWindow.didEndSheetNotification).map({ _ in () }) {
                break
            }
        }
    }
}
