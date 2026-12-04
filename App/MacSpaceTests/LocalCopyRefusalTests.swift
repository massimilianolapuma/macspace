import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// "Rimuovi copia locale" on a model that is busy (#84): `ScanModel.evictLocalCopies` removes
/// nothing then, and says why, so the sheet's "Nessuna copia locale rimossa" comes with a reason.
/// No cloud item is needed: the model refuses before it looks at any. Serialized: each test runs a
/// whole scan on the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct LocalCopyRefusalTests {
    /// A throwaway folder with `A/old.bin` and `junk/x.bin`, its target and the path the model
    /// scans it at.
    private func fixture() throws -> (folder: ThrowawayFolder, target: ScanTarget, root: String) {
        let folder = try ThrowawayFolder()
        try folder.file("A/old.bin", bytes: 4096)
        try folder.file("junk/x.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        return (folder, target, ScanModel.root(of: target).path)
    }

    /// Why `result` removed nothing without asking the store; nil when the store was asked.
    private func refusal(_ result: Result<EvictOutcome, LocalCopyRefusal>) -> LocalCopyRefusal? {
        if case let .failure(refusal) = result { refusal } else { nil }
    }

    /// While the scan is still reading: the scan is why, and once it has ended nothing refuses.
    @Test func whileAScanRunsTheScanIsWhy() async throws {
        let (folder, target, root) = try fixture()
        let reads = GatedListing(path: root + "/A")
        // Also when the test throws: nothing stays waiting at the gate.
        defer { reads.gate.open() }
        let (model, _) = try makeModel(listing: { reads.wrap($0) })
        model.start(target)
        try await waitUntil { reads.gate.asked }
        try #require(model.isScanning)

        #expect(refusal(await model.evictLocalCopies([])) == .scanInProgress)

        reads.gate.open()
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }
        #expect(!reads.gate.timedOut)
        // Idle: the store is asked (it has nothing to remove here), nothing is refused.
        let idle = await model.evictLocalCopies([])
        #expect(refusal(idle) == nil)
        #expect(try idle.get().evicted.isEmpty)
        withExtendedLifetime(folder) {}
    }

    /// While a new environment is being applied to a finished scan (an app launched or quit, the
    /// apps index landing): the apps analysis is why.
    @Test func whileAnEnvironmentUpdateIsAppliedTheAppsAnalysisIsWhy() async throws {
        let (folder, target, _) = try fixture()
        let hold = TestGate()
        defer { hold.open() }
        let (model, _) = try makeModel()
        model.start(target)
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }

        // The shown store is now busy judging, held at `hold`.
        model.updateEnvironment(HeldStoreEnvironment.environment(gate: hold))
        try await waitUntil { hold.asked }
        try #require(model.environmentUpdates > 0)
        try #require(!model.isScanning)

        #expect(refusal(await model.evictLocalCopies([])) == .appsAnalysisInProgress)

        hold.open()
        try await waitUntil { model.environmentUpdates == 0 }
        #expect(!hold.timedOut)
        #expect(refusal(await model.evictLocalCopies([])) == nil)
        withExtendedLifetime(folder) {}
    }

    /// While a move to the Trash runs (the scan long ended, the Trash available): another action
    /// is why. The move itself goes through, and afterwards nothing refuses.
    @Test func whileAMoveRunsAnotherActionIsWhy() async throws {
        let (folder, target, root) = try fixture()
        let gate = TestGate()
        defer { gate.open() }
        let fakeTrash = FakeTrash(trash: folder.trash, gate: gate)
        let (model, _) = try makeModel(trash: fakeTrash)
        model.start(target)
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }
        let store = try #require(model.store)
        let id = try #require(await store.node(atPath: root + "/junk"))
        let check = await model.trashVerdicts([id])
        try #require(check.allowed == [id], "not allowed, verdict: \(String(describing: check.verdicts[id]))")

        // The move waits inside the fake Trash.
        let move = Task { await model.trash([id], expectedVerdicts: check.verdicts, keeping: nil) }
        try await waitUntil { gate.asked }
        try #require(model.isTrashing)
        try #require(model.trashUnavailableReason == nil)

        #expect(refusal(await model.evictLocalCopies([])) == .otherActionRunning)

        gate.open()
        let outcome = await move.value
        #expect(!gate.timedOut)
        #expect(outcome.moved.map(\.node) == [id])
        #expect(fakeTrash.moved == [root + "/junk"])
        #expect(!model.isTrashing)
        #expect(refusal(await model.evictLocalCopies([])) == nil)
        withExtendedLifetime(folder) {}
    }

    /// Each reason has its words; the two the Trash shares with it are said as the Trash says them.
    @Test func everyReasonHasItsWords() {
        #expect(LocalCopyRefusal.scanInProgress.text == TrashSkip.scanInProgress.text)
        #expect(LocalCopyRefusal.appsAnalysisInProgress.text == TrashSkip.appsAnalysisInProgress.text)
        let texts = [LocalCopyRefusal.scanInProgress, .appsAnalysisInProgress, .otherActionRunning].map(\.text)
        #expect(Set(texts).count == 3)
        #expect(texts.allSatisfy { !$0.isEmpty })
    }
}
