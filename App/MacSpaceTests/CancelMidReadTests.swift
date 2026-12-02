import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// "Interrompi" while the scanner is reading a folder (#92), for a refresh behind the tree on
/// screen and for a first scan with nothing on screen. The read of folder `A` is held by a
/// `GatedListing`, which lets it go once the scan's task is cancelled, as the real read does.
/// Serialized: each test runs whole scans on the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct CancelMidReadTests {
    /// A throwaway folder with `A/old.bin`, `A/gone.bin` and `B/old.bin`, its target and the path
    /// the model scans it at.
    private func fixture() throws -> (folder: ThrowawayFolder, target: ScanTarget, root: String) {
        let folder = try ThrowawayFolder()
        try folder.file("A/old.bin", bytes: 4096)
        try folder.file("A/gone.bin", bytes: 4096)
        try folder.file("B/old.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        return (folder, target, ScanModel.root(of: target).path)
    }

    /// The summary of the scan the model shows as ended, if any.
    private func finished(_ model: ScanModel) -> ScanSummary? {
        if case let .done(summary) = model.phase { summary } else { nil }
    }

    /// "Analizza" on a scanned tree, stopped while it re-reads folder `A` (the one the history
    /// names): the refresh swaps nothing in. The first scan's tree, summary and snapshot stay,
    /// nothing says an update runs, the Trash is available again, and the next "Analizza" works.
    @Test func cancellingARefreshMidReadKeepsTheShownTree() async throws {
        let (folder, target, root) = try fixture()
        let reads = GatedListing(path: root + "/A", armed: false)
        // Also when the test throws: nothing stays waiting at the gate.
        defer { reads.gate.open() }
        let (model, snapshots) = try makeModel(history: FakeChangeHistory(answer: .folders([root + "/A"])),
                                               listing: { reads.wrap($0) })
        model.start(target)
        try await settle(model)
        let first = try #require(finished(model))
        try #require(!first.wasCancelled)
        let old = try #require(model.store)
        let savedBefore = SnapshotFiles.inodes(in: snapshots)
        try #require(savedBefore.count == 1)
        try folder.file("A/new.bin", bytes: 4096)
        try folder.remove("A/gone.bin")

        reads.arm()
        model.open(target, scanIfMissing: true)
        try await waitUntil { reads.gate.asked }
        #expect(model.update == .refresh)
        model.cancel()
        try await settle(model)

        // The read was under way when the cancel came, and ended for it.
        #expect(reads.gate.cancelled)
        #expect(!reads.gate.timedOut)
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        #expect(!model.isScanning)
        #expect(model.store === old)
        #expect(await old.node(atPath: root + "/A/gone.bin") != nil)
        #expect(await old.node(atPath: root + "/A/new.bin") == nil)
        #expect(finished(model)?.duration == first.duration)
        #expect(SnapshotFiles.inodes(in: snapshots) == savedBefore)
        try await waitUntil { model.trashUnavailableReason == nil }

        // The next "Analizza", let through, brings the tree up to date.
        reads.gate.open()
        model.open(target, scanIfMissing: true)
        try await settle(model)
        let store = try #require(model.store)
        #expect(store !== old)
        #expect(await store.node(atPath: root + "/A/new.bin") != nil)
        #expect(await store.node(atPath: root + "/A/gone.bin") == nil)
        #expect(finished(model)?.wasCancelled == false)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// "Analizza" with nothing on screen, stopped while it reads folder `A`: the scan ends as
    /// cancelled, what it read stays on screen, and nothing is saved (a cancelled scan's tree is
    /// incomplete; the folder slot stays empty).
    @Test func cancellingAFirstScanMidReadEndsItCancelledAndSavesNothing() async throws {
        let (folder, target, root) = try fixture()
        let reads = GatedListing(path: root + "/A")
        // Also when the test throws: nothing stays waiting at the gate.
        defer { reads.gate.open() }
        let (model, snapshots) = try makeModel(listing: { reads.wrap($0) })
        #expect(model.store == nil)

        model.open(target, scanIfMissing: true)
        try await waitUntil { reads.gate.asked }
        #expect(model.isScanning)
        model.cancel()
        try await settle(model)

        #expect(reads.gate.cancelled)
        #expect(!reads.gate.timedOut)
        let summary = try #require(finished(model))
        #expect(summary.wasCancelled)
        #expect(!model.isScanning)
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        // The root's read named A and B before A's read began; A's read, let go by the cancel,
        // listed nothing.
        let store = try #require(model.store)
        #expect(await store.node(atPath: root + "/A") != nil)
        #expect(await store.node(atPath: root + "/B") != nil)
        #expect(await store.node(atPath: root + "/A/old.bin") == nil)
        #expect(SnapshotFiles.inodes(in: snapshots).isEmpty)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }
}
