import AppKit
import Foundation
import MacSpaceCore
import Observation

/// What the check for a new version remembers across launches: the app's defaults, or a store of
/// a test's own.
protocol UpdateStore {
    /// Whether a launch checks. On until the user turns it off.
    var checksAtLaunch: Bool { get nonmutating set }
    /// When a check last got an answer.
    var lastCheck: Date? { get nonmutating set }
    /// The version the user chose not to be told about again.
    var skippedVersion: String? { get nonmutating set }
    /// The newer release the last check found (its tag), so a launch that does not ask again
    /// still shows it; nil when that check found none.
    var foundVersion: String? { get nonmutating set }
    /// The version a launch's notice is owed for and has not been answered: the app may quit
    /// before it could show it.
    var noticeOwed: String? { get nonmutating set }
}

struct DefaultsUpdateStore: UpdateStore {
    let defaults: UserDefaults

    var checksAtLaunch: Bool {
        get { defaults.object(forKey: "updateChecksAtLaunch") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "updateChecksAtLaunch") }
    }

    var lastCheck: Date? {
        get { defaults.object(forKey: "updateLastCheck") as? Date }
        nonmutating set { defaults.set(newValue, forKey: "updateLastCheck") }
    }

    var skippedVersion: String? {
        get { defaults.string(forKey: "updateSkippedVersion") }
        nonmutating set { defaults.set(newValue, forKey: "updateSkippedVersion") }
    }

    var foundVersion: String? {
        get { defaults.string(forKey: "updateFoundVersion") }
        nonmutating set { defaults.set(newValue, forKey: "updateFoundVersion") }
    }

    var noticeOwed: String? {
        get { defaults.string(forKey: "updateNoticeOwed") }
        nonmutating set { defaults.set(newValue, forKey: "updateNoticeOwed") }
    }
}

/// The app's updates (#104, #105): it asks which release is the latest, says when it is newer
/// than the running app and, asked to, downloads it, checks it and puts it in the app's place.
/// The rules are `UpdateCheck` and `UpdateArchive`; `UpdateInstaller` downloads and swaps; this
/// side asks, remembers and tells.
@MainActor @Observable
final class UpdateModel {
    enum State: Equatable {
        /// No check yet, or a launch's check that got no answer.
        case unknown
        case checking
        case upToDate
        /// A check asked for by hand got no answer.
        case failed
        case available(AppVersion)
        /// Being downloaded and checked.
        case downloading(AppVersion)
        /// Downloaded, checked, unpacked: a relaunch installs it.
        case ready(AppVersion)
        case installFailed(AppVersion, UpdateFailure)
    }

    /// Where the latest release is downloaded from by hand.
    static let downloadPage = URL(string: "https://github.com/\(UpdateInstaller.repository)/releases/latest")!
    private nonisolated static let latestRelease =
        URL(string: "https://api.github.com/repos/\(UpdateInstaller.repository)/releases/latest")!

    /// The running version; nil when the app does not know its own (it never checks then).
    let current: AppVersion?
    /// Whether this build installs an update by itself; else it only tells where to download.
    let canInstall: Bool
    private(set) var state: State = .unknown
    /// A launch found this version and it is not skipped: the notice is owed until `answer`.
    private(set) var notice: AppVersion?
    var checksAtLaunch: Bool {
        didSet { if checksAtLaunch != oldValue { store.checksAtLaunch = checksAtLaunch } }
    }

    private let store: any UpdateStore
    private let latestTag: @Sendable () async throws -> String
    private let prepare: @Sendable (_ version: AppVersion, _ running: AppVersion) async -> Result<PreparedUpdate, UpdateFailure>
    private let relaunch: () -> Void
    private let now: () -> Date
    private let open: (URL) -> Void
    /// The launch's check is made once in a run, however many windows open.
    private var launchChecked = false
    /// "Controlla ora" came while a check was already out: its answer is told as asked by hand.
    private var askedByHand = false
    private var prepared: PreparedUpdate?

    init(current: AppVersion?, store: any UpdateStore, latestTag: @escaping @Sendable () async throws -> String,
         canInstall: Bool = false,
         prepare: @escaping @Sendable (AppVersion, AppVersion) async -> Result<PreparedUpdate, UpdateFailure> = { _, _ in .failure(.location) },
         relaunch: @escaping () -> Void = {},
         now: @escaping () -> Date = { .now }, open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.current = current
        self.store = store
        self.latestTag = latestTag
        self.canInstall = canInstall
        self.prepare = prepare
        self.relaunch = relaunch
        self.now = now
        self.open = open
        checksAtLaunch = store.checksAtLaunch
        // What the last check found still stands until the next one, if it is still newer.
        if let current, let found = store.foundVersion.flatMap(AppVersion.init), found > current {
            state = .available(found)
            if store.noticeOwed.flatMap(AppVersion.init) == found, found != store.skippedVersion.flatMap(AppVersion.init) {
                notice = found
            }
        }
    }

    /// The app's own: its version from the bundle, its defaults, GitHub, the running app.
    static func live() -> UpdateModel {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let installer = UpdateInstaller.live()
        return UpdateModel(
            current: version.flatMap(AppVersion.init), store: DefaultsUpdateStore(defaults: .standard),
            latestTag: {
                let answer = try await UpdateNetwork.fetch(latestRelease, limit: 1 << 20, accept: "application/vnd.github+json")
                guard let tag = UpdateCheck.tag(inLatestRelease: answer) else { throw URLError(.cannotParseResponse) }
                return tag
            },
            canInstall: installer.canInstall,
            prepare: { version, running in
                do throws(UpdateFailure) {
                    return .success(try await installer.prepare(version, running: running))
                } catch {
                    return .failure(error)
                }
            },
            relaunch: { AppRelaunch.now() })
    }

    /// The check of a launch: once in a run, when it is on and a day has passed since the last
    /// answer. Silent when it gets none; a newer version that is not skipped leaves `notice`.
    /// False when this run's launch check was already made (another window's): the caller that
    /// made it is the one to show the notice.
    @discardableResult
    func checkAtLaunch() async -> Bool {
        guard !launchChecked else { return false }
        launchChecked = true
        guard checksAtLaunch, UpdateCheck.isDue(last: store.lastCheck, now: now()) else { return true }
        await check(byHand: false)
        return true
    }

    /// "Controlla ora": always asks, and says so when it gets no answer. What it finds shows in
    /// Settings, skipped or not; no notice.
    func checkNow() async {
        await check(byHand: true)
    }

    private func check(byHand: Bool) async {
        guard let current else { return }
        switch state {
        case .checking:
            // The check already out answers for this one too, as asked by hand.
            if byHand { askedByHand = true }
            return
        case .downloading, .ready:
            return
        case .unknown, .upToDate, .failed, .available, .installFailed:
            break
        }
        let before = state
        state = .checking
        let tag = try? await latestTag()
        let byHand = byHand || askedByHand
        askedByHand = false
        guard let tag, let latest = AppVersion(tag) else {
            // By hand: said. At launch: silent, what was known before stands.
            if byHand { state = .failed } else if case .available = before { state = before } else { state = .unknown }
            return
        }
        store.lastCheck = now()
        let finding = UpdateCheck.finding(current: current, latest: latest)
        switch finding {
        case .upToDate:
            state = .upToDate
            store.foundVersion = nil
            store.noticeOwed = nil
            notice = nil
        case let .available(version):
            state = .available(version)
            store.foundVersion = version.tag
            if !byHand, UpdateCheck.notifies(finding, skipped: store.skippedVersion.flatMap(AppVersion.init)) {
                notice = version
                store.noticeOwed = version.tag
            }
        }
    }

    enum Answer {
        case update, later, skip
    }

    /// The user's answer to the notice. "Più tardi" leaves it for the next launch that checks.
    /// "Aggiorna" is then `install()`, or the download page when this build installs nothing.
    func answer(_ answer: Answer) {
        guard let version = notice else { return }
        notice = nil
        store.noticeOwed = nil
        switch answer {
        case .update: if !canInstall { openDownloadPage() }
        case .later: break
        case .skip: store.skippedVersion = version.text
        }
    }

    /// Downloads the available version and checks it: `ready`, or `installFailed` with the reason.
    func install() async {
        guard let current, canInstall else { return }
        let version: AppVersion
        switch state {
        case let .available(found), let .installFailed(found, _): version = found
        default: return
        }
        state = .downloading(version)
        switch await prepare(version, current) {
        case let .success(update):
            prepared = update
            state = .ready(version)
        case let .failure(failure):
            state = .installFailed(version, failure)
        }
    }

    /// Puts the ready update in the app's place and relaunches into it.
    func relaunchToInstall() {
        guard case let .ready(version) = state, let update = prepared else { return }
        do {
            try update.install()
            prepared = nil
            relaunch()
        } catch {
            update.discard()
            prepared = nil
            state = .installFailed(version, .replace)
        }
    }

    func openDownloadPage() {
        open(Self.downloadPage)
    }
}

/// Opens a new instance of the app and quits this one.
@MainActor
enum AppRelaunch {
    static func now() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
