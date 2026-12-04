import Foundation

/// A released version of the app: "0.3.0", or its tag "v0.3.0". One to four numbers; anything
/// else (a word, a pre-release suffix, an empty field) is no version, so a tag that is not a
/// release of the app is never taken for one.
public struct AppVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The version as written, without the tag's "v": what the app shows.
    public let text: String
    /// The text it was read from, the "v" kept: a release's tag, as its download addresses spell
    /// it. Only letters "v"/"V", digits and dots, so it is safe as a part of an address.
    public let tag: String
    /// Its numbers without the trailing zeros: "0.3" and "0.3.0" are the same version.
    private let numbers: [Int]

    public init?(_ text: String) {
        let tag = text
        var text = Substring(text)
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 4).contains(fields.count) else { return nil }
        var numbers: [Int] = []
        for field in fields {
            // ASCII digits only, and few: no sign, no space, nothing `Int` would overflow on.
            guard (1 ... 6).contains(field.count), field.utf8.allSatisfy({ (48 ... 57).contains($0) }),
                  let number = Int(field) else { return nil }
            numbers.append(number)
        }
        while numbers.last == 0 { numbers.removeLast() }
        self.text = String(text)
        self.tag = tag
        self.numbers = numbers
    }

    public var description: String { text }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.numbers == rhs.numbers }

    public func hash(into hasher: inout Hasher) { hasher.combine(numbers) }

    /// Number by number: 0.10.0 is after 0.9.2.
    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0 ..< max(lhs.numbers.count, rhs.numbers.count) {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
