import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// "Analizza" on a folder this launch already scanned (`open(_:scanIfMissing: true)`): the tree on
/// screen is brought up to date from what the history says changed, and stays when that is
/// cancelled. Serialized: each test runs whole scans on the main actor, and waits on the model's
/// own work.
@Suite(.serialized) @MainActor
struct RefreshTests {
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

    /// Scans `target` to its end, then changes the disk behind the model's back: `A/new.bin` and
    /// `B/new.bin` appear, `A/gone.bin` goes. The tree on screen is the one from before.
    private func scanThenChangeTheDisk(_ model: ScanModel, _ target: ScanTarget, in folder: ThrowawayFolder,
                                       root: String) async throws {
        model.start(target)
        try await settle(model)
        guard case let .done(summary) = model.phase, !summary.wasCancelled else {
            Issue.record("the first scan did not end: \(model.phase)")
            throw FirstScanFailed()
        }
        try folder.file("A/new.bin", bytes: 4096)
        try folder.file("B/new.bin", bytes: 4096)
        try folder.remove("A/gone.bin")
        let store = try #require(model.store)
        try #require(await store.node(atPath: root + "/A/gone.bin") != nil)
        try #require(await store.node(atPath: root + "/A/new.bin") == nil)
    }

    private struct FirstScanFailed: Error {}

    @Test func analizzaRereadsOnlyTheChangedFolders() async throws {
        let (folder, target, root) = try fixture()
        let (model, _) = try makeModel(history: FakeChangeHistory(answer: .folders([root + "/A"])))
        try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        try await settle(model)

        let store = try #require(model.store)
        #expect(await store.node(atPath: root + "/A/new.bin") != nil)
        #expect(await store.node(atPath: root + "/A/gone.bin") == nil)
        // B was not reread: the history did not name it, and its listing, read from disk in this
        // launch, is trusted (core's `refreshFromATreeInMemoryTrustsWhatThisLaunchRead`). A full
        // rescan would list `B/new.bin`.
        #expect(await store.node(atPath: root + "/B/new.bin") == nil)
        #expect(model.update == nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    @Test func cancelDuringAnalizzaKeepsTheTreeAndClearsItsState() async throws {
        let (folder, target, root) = try fixture()
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        try await scanThenChangeTheDisk(model, target, in: folder, root: root)
        // Only the refresh asks the gate: the first scan went past it.
        #expect(!gate.asked)

        model.open(target, scanIfMissing: true)
        // The refresh is held where it asks the history what changed.
        try await waitUntil { model.update == .refresh && gate.asked }
        model.cancel()
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        gate.open()
        try await settle(model)

        #expect(model.update == nil)
        // The old tree stays: nothing of the disk's changes is in it.
        let store = try #require(model.store)
        #expect(await store.node(atPath: root + "/A/gone.bin") != nil)
        #expect(await store.node(atPath: root + "/A/new.bin") == nil)
        // The refresh was held by the gate until `open()`, not let through by its timeout.
        #expect(!gate.timedOut)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }
}
