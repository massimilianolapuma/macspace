import Foundation
import MacSpaceCore
@testable import MacSpace

/// `waitUntil` gave up: its condition was still false after the timeout.
struct WaitTimedOut: Error {}

/// Waits until `condition` holds, checking every 10 ms; throws `WaitTimedOut` after `timeout`. For
/// a state the model publishes on the way (a snapshot shown, a refresh started); for the end of a
/// scan, `ScanModel.settled()`.
func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while await !condition() {
        guard clock.now < deadline else { throw WaitTimedOut() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// A model that touches nothing of the owner's: its snapshots in `snapshots` (nil: a new folder
/// in the system's temporary folder, removed when the test process exits), its Trash `trash` (nil:
/// none, every move fails), no Full Disk Access, and a safety environment with an empty apps index,
/// so `~/Library` items are judged (the Trash would wait for the index otherwise).
///
/// `history` is what a refresh asks what changed since the tree it starts from (`ScanModel.update`);
/// the stores get a history that reports no change, so a `GatedChangeHistory` holds only the refresh.
@MainActor
func makeModel(history: any ChangeHistory = FakeChangeHistory(), trash: FakeTrash? = nil,
               snapshots: SnapshotFolder? = nil) throws -> (ScanModel, SnapshotFolder) {
    let snapshots = try snapshots ?? TemporarySnapshots.newFolder()
    let dependencies = ScanDependencies(
        snapshots: snapshots,
        diskActions: trash ?? NoDiskActions(),
        changeHistory: { timeout in timeout == nil ? FakeChangeHistory() : history },
        hasFullDiskAccess: { false })
    let model = ScanModel(dependencies: dependencies)
    model.updateEnvironment(SafetyEnvironmentProvider.environment(apps: AppsIndex(records: [])))
    return (model, snapshots)
}

/// The disk actions of a model whose test gave no Trash: every action fails, nothing is touched.
private struct NoDiskActions: DiskActions {
    func moveToTrash(_ path: String) throws -> String? { throw POSIXError(.EPERM) }
    func evictLocalCopy(_ path: String) throws { throw POSIXError(.EPERM) }
}

/// The snapshot folders `makeModel` makes: all below one folder of this test process in the
/// system's temporary folder, removed when the process exits.
private enum TemporarySnapshots {
    static let parent: URL = {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "MacSpaceTests-snapshots-\(UUID().uuidString)", directoryHint: .isDirectory)
        atexit { try? FileManager.default.removeItem(at: TemporarySnapshots.parent) }
        return url
    }()

    /// A folder of its own for one model; `SnapshotFolder` creates it at the first save.
    static func newFolder() throws -> SnapshotFolder {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return SnapshotFolder(url: parent.appending(path: UUID().uuidString, directoryHint: .isDirectory))
    }
}
