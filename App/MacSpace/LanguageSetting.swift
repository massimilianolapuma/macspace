import AppKit
import Foundation
import Observation

/// The language the app runs in (#100): the system's choice, or one of the app's own.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, italian, english

    var id: Self { self }

    /// The language's code; nil for the system's choice.
    var code: String? {
        switch self {
        case .system: nil
        case .italian: "it"
        case .english: "en"
        }
    }
}

/// Where the choice is kept: the app's own preferred languages, or a store of a test's own, so no
/// test writes the owner's.
protocol LanguageStore {
    /// The app's preferred languages, the first one counting; nil when it follows the system's.
    var appLanguages: [String]? { get nonmutating set }
}

/// The app's `AppleLanguages`: what macOS reads at launch to pick the language, and what System
/// Settings › Language & Region › Applications writes. So the two places show the same choice.
struct DefaultsLanguageStore: LanguageStore {
    private static let key = "AppleLanguages"

    let defaults: UserDefaults
    /// The app's own domain: `defaults.array(forKey:)` would answer the system's list too.
    let domain: String

    var appLanguages: [String]? {
        get { defaults.persistentDomain(forName: domain)?[Self.key] as? [String] }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.key)
            } else {
                defaults.removeObject(forKey: Self.key)
            }
        }
    }
}

/// The language choice of the Settings window. macOS picks the language as the app starts, so a
/// new choice takes a relaunch: `needsRelaunch` says when one is owed.
@MainActor @Observable
final class LanguageSetting {
    private let store: any LanguageStore
    /// The Mac's region ("IT"): kept in the language written, so the formats stay the region's and
    /// English is the region's English ("Bin" on an Italian or British Mac, "Trash" on a US one).
    private let region: String?
    /// The choice the running app started with.
    let atLaunch: AppLanguage

    var choice: AppLanguage {
        didSet {
            guard choice != oldValue else { return }
            store.appLanguages = choice.code.map { [Self.identifier($0, region: region)] }
        }
    }

    var needsRelaunch: Bool { choice != atLaunch }

    init(store: any LanguageStore, region: String? = Locale.current.region?.identifier) {
        self.store = store
        self.region = region
        let stored = Self.choice(for: store.appLanguages)
        choice = stored
        atLaunch = stored
    }

    /// The choice a stored list stands for. A language the app does not have (set from System
    /// Settings) reads as the system's choice: the app shows its fallback for it either way.
    static func choice(for languages: [String]?) -> AppLanguage {
        guard let first = languages?.first else { return .system }
        let code = Locale.Language(identifier: first).languageCode?.identifier
        return AppLanguage.allCases.first { $0.code == code } ?? .system
    }

    /// "en" in region "IT" is "en-IT".
    static func identifier(_ code: String, region: String?) -> String {
        region.map { "\(code)-\($0)" } ?? code
    }

    /// Opens a new instance of the app and quits this one.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
