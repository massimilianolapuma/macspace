import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// `ScanModel` scanning a throwaway folder, start to end. Serialized: each test runs whole scans on
/// the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct ScanTests {
    @Test func folderScanShowsTheTreeAndSavesTheSnapshot() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        try folder.file("sub/b.bin", bytes: 8192)
        let (model, snapshots) = try makeModel()
        let target = ScanTarget.folder(folder.scanRoot)

        model.start(target)
        try await settle(model)

        guard case let .done(summary) = model.phase else {
            Issue.record("the scan did not end: \(model.phase)")
            return
        }
        #expect(!summary.wasCancelled)
        #expect(!model.isScanning)
        #expect(model.biggest.map(\.name) == ["sub", "a.bin"])
        // Saved in the test's snapshot folder, with the injected Full Disk Access answer (false).
        let saved = try #require(snapshots.load(ScanModel.savedTarget(target)))
        #expect(saved.hadFullDiskAccess == false)
        #expect(saved.target == .folder(path: ScanModel.root(of: .folder(folder.scanRoot)).path))
    }
}
