import Foundation
import Testing

/// The string catalog (#100): the keys are the Italian text, and every key carries a finished
/// Italian and English text with the same format specifiers, so no label falls back to another
/// language and no argument is dropped or misread.
///
/// English is the app's fallback language (a French system reads English), so the built Italian
/// table must hold every string: a key without its own Italian text would read in English on an
/// Italian system.
///
/// Read from the source tree (the built bundle only holds the compiled tables).
struct LocalizationCatalogTests {
    @Test func everyKeyHasAFinishedTextInBothLanguages() throws {
        let catalog = try Catalog.load()
        for language in ["it", "en"] {
            let missing = catalog.strings.filter { $0.value.units(in: language).isEmpty }.map(\.key).sorted()
            #expect(missing.isEmpty, "No \(language) text: \(missing)")
        }
        var unfinished: [String] = []
        for (key, entry) in catalog.strings {
            for language in ["it", "en"] {
                for unit in entry.units(in: language)
                where unit.state != "translated" || unit.value.trimmingCharacters(in: .whitespaces).isEmpty {
                    unfinished.append("\(language): \(key)")
                }
            }
        }
        #expect(unfinished.isEmpty, "Empty or not marked translated: \(unfinished.sorted())")
    }

    /// The English text takes the arguments of the Italian one, in the same order. A plural form
    /// may also match another Italian form ("e un'altra" has no number).
    @Test func englishKeepsTheItalianFormatSpecifiers() throws {
        let catalog = try Catalog.load()
        var mismatched: [String] = []
        for (key, entry) in catalog.strings {
            let italian = entry.units(in: "it")
            let allowed = Set((italian.isEmpty ? [key] : italian.map(\.value)).map(Catalog.specifiers))
            let main = Catalog.specifiers(italian.first { $0.form == nil || $0.form == "other" }?.value ?? key)
            for unit in entry.units(in: "en") {
                let found = Catalog.specifiers(unit.value)
                let matches = unit.form == nil || unit.form == "other" ? found == main : allowed.contains(found)
                if !matches { mismatched.append("\(key) → \(unit.value)") }
            }
        }
        #expect(mismatched.isEmpty, "Different format specifiers: \(mismatched.sorted())")
    }

    @Test func italianStaysTheSourceLanguage() throws {
        #expect(try Catalog.load().sourceLanguage == "it")
    }

    /// The built app: both languages, and English for a system in neither.
    @Test func theAppFallsBackToEnglish() {
        #expect(Bundle.main.developmentLocalization == "en")
        #expect(Set(Bundle.main.localizations).isSuperset(of: ["it", "en"]))
        for (preferred, expected) in [("fr", "en"), ("de-CH", "en"), ("it-CH", "it"), ("en-IT", "en"), ("it", "it")] {
            let chosen = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: [preferred])
            #expect(chosen.first == expected, "\(preferred) reads \(chosen)")
        }
    }

    @Test func readsSpecifiersInOrder() {
        #expect(Catalog.specifiers("Disco: %@ occupati su %lld, circa %lld%%") == ["%@", "%lld", "%lld"])
        #expect(Catalog.specifiers("%2$@ of %1$lld") == ["%lld", "%@"])
        #expect(Catalog.specifiers("Fine").isEmpty)
    }
}

private struct Catalog {
    struct Unit {
        /// The plural form ("one", "other"); nil for a plain string.
        let form: String?
        let state: String
        let value: String
    }

    struct Entry {
        let localizations: [String: Any]

        /// The texts of `language`: one, or one for each plural form. Empty when it has none.
        func units(in language: String) -> [Unit] {
            guard let localization = localizations[language] as? [String: Any] else { return [] }
            if let unit = localization["stringUnit"] as? [String: Any] { return [Self.unit(unit, form: nil)] }
            let variations = localization["variations"] as? [String: Any]
            guard let plural = variations?["plural"] as? [String: Any] else { return [] }
            return plural.keys.sorted().compactMap { form in
                ((plural[form] as? [String: Any])?["stringUnit"] as? [String: Any]).map { Self.unit($0, form: form) }
            }
        }

        private static func unit(_ unit: [String: Any], form: String?) -> Unit {
            Unit(form: form, state: unit["state"] as? String ?? "", value: unit["value"] as? String ?? "")
        }
    }

    let sourceLanguage: String
    let strings: [String: Entry]

    static func load(from file: String = #filePath) throws -> Catalog {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MacSpace/Resources/Localizable.xcstrings")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        return Catalog(sourceLanguage: root["sourceLanguage"] as? String ?? "",
                       strings: strings.mapValues { Entry(localizations: $0["localizations"] as? [String: Any] ?? [:]) })
    }

    /// The format specifiers of `text` in argument order ("%@", "%lld"), positions applied; "%%" is
    /// a literal percent sign.
    static func specifiers(_ text: String) -> [String] {
        let pattern = /%(?:(\d+)\$)?(@|l{0,2}[dux]|\.?\d*f)/
        var plain: [String] = []
        var positional: [Int: String] = [:]
        for match in text.replacing("%%", with: "").matches(of: pattern) {
            let kind = "%" + match.output.2
            if let position = match.output.1.flatMap({ Int($0) }) { positional[position] = kind } else { plain.append(kind) }
        }
        return positional.isEmpty ? plain : positional.keys.sorted().compactMap { positional[$0] }
    }
}
