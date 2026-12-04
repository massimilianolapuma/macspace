import AppKit
import MacSpaceCore

/// The notice of a new version (#105), shown once the launch's check has found one: an alert of
/// the app's, not of a window, so it shows once however many windows are open.
@MainActor
enum UpdateNotice {
    /// The launch's check, then its notice when one is owed.
    static func atLaunch(_ updates: UpdateModel) async {
        guard await updates.checkAtLaunch(), let version = updates.notice, let current = updates.current else { return }
        // Not over a sheet that is up as the app opens (the Full Disk Access one): after it.
        await sheetsEnded()
        guard updates.notice == version else { return }
        updates.answer(ask(new: version, current: current))
    }

    private static func ask(new: AppVersion, current: AppVersion) -> UpdateModel.Answer {
        let alert = NSAlert()
        alert.messageText = String(localized: "È disponibile MacSpace \(new.text)")
        alert.informativeText = String(localized: "Stai usando la versione \(current.text). La nuova si scarica dalla pagina di MacSpace su GitHub e si installa a mano, come la prima volta.")
        alert.addButton(withTitle: String(localized: "Scarica"))
        alert.addButton(withTitle: String(localized: "Più tardi"))
        alert.addButton(withTitle: String(localized: "Salta questa versione"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .download
        case .alertThirdButtonReturn: return .skip
        default: return .later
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
