import Foundation
import Testing

/// The string catalog (#100): the keys are the Italian text, and every key carries a finished
/// Italian, English and British English text ("Bin" for "Trash", as the Finder says there) with
/// the same format specifiers, so no label falls back to another language and no argument is
/// dropped or misread.
///
/// English is the app's fallback language (a French system reads English). The compiler writes a
/// language's table from the texts the catalog holds for it, not from the keys: with no Italian
/// texts the built app had no Italian table, and an Italian system read English. So each key has
/// its own Italian text.
///
/// Read from the source tree (the built bundle only holds the compiled tables). That a string in
/// the code is in the catalog at all is the build's check (`scripts/check-localized-strings.py`).
struct LocalizationCatalogTests {
    @Test func everyKeyHasAFinishedTextInEveryLanguage() throws {
        let catalog = try Catalog.load()
        for language in Catalog.languages {
            let missing = catalog.strings.filter { $0.value.units(in: language).isEmpty }.map(\.key).sorted()
            #expect(missing.isEmpty, "No \(language) text: \(missing)")
        }
        var unfinished: [String] = []
        for (key, entry) in catalog.strings {
            for language in Catalog.languages {
                for unit in entry.units(in: language)
                where unit.state != "translated" || unit.value.trimmingCharacters(in: .whitespaces).isEmpty {
                    unfinished.append("\(language): \(key)")
                }
            }
        }
        #expect(unfinished.isEmpty, "Empty or not marked translated: \(unfinished.sorted())")
    }

    /// Both texts take the arguments the key names (the call site passes those), in the same order.
    /// A plural form other than "other" may also match another form ("e un'altra" has no number).
    @Test func everyTextKeepsTheKeysFormatSpecifiers() throws {
        let catalog = try Catalog.load()
        var mismatched: [String] = []
        for (key, entry) in catalog.strings {
            let main = Catalog.specifiers(key)
            let allowed = Set(entry.units(in: "it").map { Catalog.specifiers($0.value) } + [main])
            for language in Catalog.languages {
                for unit in entry.units(in: language) {
                    let found = Catalog.specifiers(unit.value)
                    let matches = unit.form == nil || unit.form == "other" ? found == main : allowed.contains(found)
                    if !matches { mismatched.append("\(language): \(key) → \(unit.value)") }
                }
            }
        }
        #expect(mismatched.isEmpty, "Different format specifiers: \(mismatched.sorted())")
    }

    /// A plural set without "other" compiles, and then has no text for most numbers.
    @Test func everyPluralHasItsOtherForm() throws {
        let catalog = try Catalog.load()
        var incomplete: [String] = []
        for (key, entry) in catalog.strings {
            for language in Catalog.languages {
                let forms = entry.units(in: language).compactMap(\.form)
                if !forms.isEmpty, !forms.contains("other") { incomplete.append("\(language): \(key)") }
            }
        }
        #expect(incomplete.isEmpty, "No \"other\" form: \(incomplete.sorted())")
    }

    @Test func italianStaysTheSourceLanguage() throws {
        #expect(try Catalog.load().sourceLanguage == "it")
    }

    /// The built app: both languages, and English for a system in neither.
    @Test func theAppFallsBackToEnglish() {
        #expect(Bundle.main.developmentLocalization == "en")
        #expect(Set(Bundle.main.localizations).isSuperset(of: Catalog.languages))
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

    /// The languages every key has a text in.
    static let languages = ["it", "en", "en-GB"]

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
