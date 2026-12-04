import Foundation
import Testing
@testable import MacSpace

/// `LanguageSetting`: the language choice of the Settings window (#100), kept in a
/// `FakeLanguageStore`, never in the app's defaults.
@MainActor
struct LanguageSettingTests {
    @Test func followsTheSystemWhenNothingIsStored() {
        let setting = LanguageSetting(store: FakeLanguageStore(), region: "IT")
        #expect(setting.choice == .system)
        #expect(!setting.needsRelaunch)
    }

    @Test func readsTheLanguageStoredWhateverItsRegion() {
        #expect(LanguageSetting(store: FakeLanguageStore(["it-IT"]), region: "IT").choice == .italian)
        #expect(LanguageSetting(store: FakeLanguageStore(["en-GB", "it-IT"]), region: "IT").choice == .english)
        #expect(LanguageSetting(store: FakeLanguageStore(["en"]), region: nil).choice == .english)
    }

    /// French, set from System Settings: the app has no French and shows its fallback.
    @Test func aLanguageTheAppLacksReadsAsTheSystems() {
        #expect(LanguageSetting(store: FakeLanguageStore(["fr-FR"]), region: "FR").choice == .system)
    }

    @Test func aChoiceIsStoredWithTheRegionAndOwesARelaunch() {
        let store = FakeLanguageStore()
        let setting = LanguageSetting(store: store, region: "IT")
        setting.choice = .english
        #expect(store.appLanguages == ["en-IT"])
        #expect(setting.needsRelaunch)
        setting.choice = .italian
        #expect(store.appLanguages == ["it-IT"])
        #expect(setting.needsRelaunch)
    }

    @Test func withoutARegionTheLanguageAloneIsStored() {
        let store = FakeLanguageStore()
        LanguageSetting(store: store, region: nil).choice = .italian
        #expect(store.appLanguages == ["it"])
    }

    @Test func backToTheSystemRemovesTheStoredLanguageAndOwesNothing() {
        let store = FakeLanguageStore(["it-IT"])
        let setting = LanguageSetting(store: store, region: "IT")
        setting.choice = .system
        #expect(store.appLanguages == nil)
        #expect(setting.needsRelaunch)
        setting.choice = .italian
        #expect(store.appLanguages == ["it-IT"])
        #expect(!setting.needsRelaunch)
    }
}
