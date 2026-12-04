import Dispatch
import MacSpaceCore

/// What `ScanModel` reaches outside the scanned tree for (#90): the app uses `live`; the tests
/// give a model a snapshot folder, a Trash and a change history of their own, so no test reads or
/// writes the owner's.
struct ScanDependencies: Sendable {
    /// Where finished scans are saved, and read back from.
    var snapshots: SnapshotFolder
    /// The Trash, and the removal of iCloud local copies.
    var diskActions: any DiskActions
    /// What changed on disk since a scan. With `nil`, the history a store keeps to check the items
    /// of a move against; with a timeout, the one a refresh asks what changed since its snapshot,
    /// which may wait that long for the answer (`ScanModel.update`).
    var changeHistory: @Sendable (_ timeout: DispatchTimeInterval?) -> any ChangeHistory
    /// Whether MacSpace has Full Disk Access now.
    var hasFullDiskAccess: @Sendable () -> Bool
    /// The reader of every folder a scan lists, given the one the model picked (the disk's, or a
    /// refresh's saved listings where nothing changed). The app reads with it as given; a test
    /// holds a read there to act while the scanner is mid-read (#92).
    var listing: @Sendable (_ reader: @escaping ListingReader) -> ListingReader
    /// How the model ends what it shows for a moment (the rows a clicked "altri" lights up,
    /// `ScanModel.mergedFlashTime`): `then` runs once, on the main actor, when the time is up. The
    /// app sleeps; a test holds each wait and runs its `then` itself (#83).
    var pause: @MainActor @Sendable (Duration, _ then: @escaping @MainActor () -> Void) -> Void = { time, then in
        Task {
            try? await Task.sleep(for: time)
            then()
        }
    }

    /// The real ones.
    static let live = ScanDependencies(
        snapshots: .standard,
        diskActions: SystemDiskActions(),
        changeHistory: { timeout in
            if let timeout { SystemChangeHistory(timeout: timeout) } else { SystemChangeHistory() }
        },
        hasFullDiskAccess: { FullDiskAccess.isGranted },
        listing: { $0 })
}
