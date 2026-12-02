import Darwin
import Foundation
import MacSpaceCore

/// A safety environment that holds the store judging against it: its write check (rule 9 of
/// `SafetyRules`, asked on the store's actor for each item judged) waits at `gate`. Handed to a
/// model (`updateEnvironment`), the shown store stays busy with the first verdict it is asked for
/// until `gate.open()`, and everything else that waits on that store waits with it: what a slow
/// environment update (the apps index landing on a whole disk's tree) does for seconds.
enum HeldStoreEnvironment {
    /// Marks the environment among the running bundle IDs: the model's own environments (the apps
    /// running now) never hold it.
    static let marker = "macspace.tests.held-store"

    static func environment(gate: TestGate) -> SafetyEnvironment {
        SafetyEnvironment(home: NSHomeDirectory(), apps: AppsIndex(records: []), runningBundleIDs: [marker],
                          runningAppPaths: [], now: UInt32(clamping: Int64(Date.now.timeIntervalSince1970)),
                          isWritable: { path in
                              gate.pass()
                              return access(path, W_OK) == 0
                          })
    }

    /// Whether `environment` is one made here.
    static func isHeld(_ environment: SafetyEnvironment?) -> Bool {
        environment?.runningBundleIDs.contains(marker) == true
    }
}
