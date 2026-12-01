import Foundation
@testable import MacSpace

/// Where a test's `TargetModel` remembers the last target, in place of the app's defaults: a
/// dictionary of the test's own, so the owner's defaults are neither read nor written.
final class FakeTargetMemory: TargetMemory {
    private var values: [String: Any]

    /// `values`: what an earlier launch left.
    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    /// The keys written so far, sorted.
    var keys: [String] { values.keys.sorted() }

    func string(forKey key: String) -> String? { values[key] as? String }

    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
