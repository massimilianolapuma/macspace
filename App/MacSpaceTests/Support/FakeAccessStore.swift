@testable import MacSpace

/// What a test's `AccessModel` remembers across launches, in place of the app's defaults.
final class FakeAccessStore: AccessStore {
    var hadAccess: Bool
    var declined: Bool

    /// What an earlier launch left.
    init(hadAccess: Bool = false, declined: Bool = false) {
        self.hadAccess = hadAccess
        self.declined = declined
    }
}
