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
}

/// The check for a new version (#105): it asks which release is the latest and says whether it
/// is newer than the running app. Nothing is downloaded or installed: "Scarica" opens the
/// releases page. The rules are `UpdateCheck`; this side asks, remembers and tells.
@MainActor @Observable
final class UpdateModel {
    enum State: Equatable {
        /// No check yet in this run, or a launch's check that got no answer.
        case unknown
        case checking
        case upToDate
        case available(AppVersion)
        /// A check asked for by hand got no answer.
        case failed
    }

    /// Where the latest release is downloaded from.
    static let downloadPage = URL(string: "https://github.com/massimilianolapuma/macspace/releases/latest")!
    private nonisolated static let latestRelease = URL(string: "https://api.github.com/repos/massimilianolapuma/macspace/releases/latest")!

    /// The running version; nil when the app does not know its own (it never checks then).
    let current: AppVersion?
    private(set) var state: State = .unknown
    /// A launch's check found this version and it is not skipped: the notice is owed until
    /// `answer` is called.
    private(set) var notice: AppVersion?
    var checksAtLaunch: Bool {
        didSet { if checksAtLaunch != oldValue { store.checksAtLaunch = checksAtLaunch } }
    }

    private let store: any UpdateStore
    private let latestTag: @Sendable () async throws -> String
    private let now: () -> Date
    private let open: (URL) -> Void
    /// The launch's check is made once in a run, however many windows open.
    private var launchChecked = false

    init(current: AppVersion?, store: any UpdateStore, latestTag: @escaping @Sendable () async throws -> String,
         now: @escaping () -> Date = { .now }, open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.current = current
        self.store = store
        self.latestTag = latestTag
        self.now = now
        self.open = open
        checksAtLaunch = store.checksAtLaunch
    }

    /// The app's own: its version from the bundle, its defaults, GitHub.
    static func live() -> UpdateModel {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return UpdateModel(current: version.flatMap(AppVersion.init), store: DefaultsUpdateStore(defaults: .standard),
                           latestTag: { try await UpdateModel.latestTagFromGitHub() })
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
        guard let current, state != .checking else { return }
        state = .checking
        guard let tag = try? await latestTag(), let latest = AppVersion(tag) else {
            state = byHand ? .failed : .unknown
            return
        }
        store.lastCheck = now()
        let finding = UpdateCheck.finding(current: current, latest: latest)
        switch finding {
        case .upToDate: state = .upToDate
        case let .available(version): state = .available(version)
        }
        if !byHand, UpdateCheck.notifies(finding, skipped: store.skippedVersion.flatMap(AppVersion.init)) {
            notice = latest
        }
    }

    enum Answer {
        case download, later, skip
    }

    /// The user's answer to the notice. "Più tardi" leaves it for the next launch that checks.
    func answer(_ answer: Answer) {
        guard let version = notice else { return }
        notice = nil
        switch answer {
        case .download: openDownloadPage()
        case .later: break
        case .skip: store.skippedVersion = version.text
        }
    }

    func openDownloadPage() {
        open(Self.downloadPage)
    }

    /// Asks GitHub for the latest release and answers its tag. The request says nothing of the
    /// Mac: no cookie, no cache, a fixed name and language in place of the system's own.
    private nonisolated static func latestTagFromGitHub() async throws -> String {
        var request = URLRequest(url: latestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacSpace", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1 << 20,
              let tag = UpdateCheck.tag(inLatestRelease: data) else { throw URLError(.badServerResponse) }
        return tag
    }
}
