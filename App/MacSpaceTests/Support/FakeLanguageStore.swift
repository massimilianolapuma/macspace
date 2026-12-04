import Foundation
@testable import MacSpace

/// Where a test's `LanguageSetting` keeps the choice, in place of the app's defaults: the owner's
/// language is neither read nor changed.
final class FakeLanguageStore: LanguageStore {
    var appLanguages: [String]?

    /// `appLanguages`: what an earlier launch, or System Settings, left.
    init(_ appLanguages: [String]? = nil) {
        self.appLanguages = appLanguages
    }
}
