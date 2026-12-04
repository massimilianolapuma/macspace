import Foundation
@testable import MacSpace

/// What a test's `UpdateModel` remembers across launches, in place of the app's defaults.
final class FakeUpdateStore: UpdateStore {
    var checksAtLaunch: Bool
    var lastCheck: Date?
    var skippedVersion: String?
    var foundVersion: String?
    var noticeOwed: String?

    /// What an earlier launch left.
    init(checksAtLaunch: Bool = true, lastCheck: Date? = nil, skippedVersion: String? = nil,
         foundVersion: String? = nil, noticeOwed: String? = nil) {
        self.checksAtLaunch = checksAtLaunch
        self.lastCheck = lastCheck
        self.skippedVersion = skippedVersion
        self.foundVersion = foundVersion
        self.noticeOwed = noticeOwed
    }
}
