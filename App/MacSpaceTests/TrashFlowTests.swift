import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// Moving an item to the Trash, as the confirmation sheet does it (`trashVerdicts`, then `trash`
/// with the verdicts shown), on a model whose Trash is a folder of the test's: the real safety
/// rules judge the item, nothing reaches the real Trash. Serialized: the test runs a whole scan on
/// the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct TrashFlowTests {
    @Test func trashMovesToTheFakeTrashAndDropsTheItem() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("junk/x.bin", bytes: 4096)
        try folder.file("keep.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let fakeTrash = FakeTrash(trash: folder.trash)
        let (model, _) = try makeModel(trash: fakeTrash)

        model.start(target)
        try await settle(model)
        // The scan's end and the environment have landed: the Trash is available.
        try await waitUntil { model.trashUnavailableReason == nil }
        let store = try #require(model.store)
        let id = try #require(await store.node(atPath: root + "/junk"))
        #expect(model.biggest.map(\.name).contains("junk"))

        // What the sheet asks before moving: the real rules allow the item here.
        let check = await model.trashVerdicts([id])
        try #require(check.allowed == [id], "not allowed, verdict: \(String(describing: check.verdicts[id]))")
        let outcome = await model.trash([id], expectedVerdicts: check.verdicts, keeping: nil)

        // It moved, through the fake Trash only, into the test's folder.
        #expect(outcome.moved.map(\.node) == [id])
        #expect(outcome.skipped.isEmpty)
        #expect(fakeTrash.moved == [root + "/junk"])
        let trashed = folder.trash.appending(path: "junk/x.bin").path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: trashed))
        #expect(!FileManager.default.fileExists(atPath: root + "/junk"))
        // The tree dropped it: no node at its path, or one marked removed.
        if let node = await store.node(atPath: root + "/junk") {
            let row = try #require(await store.row(node))
            #expect(row.flags.contains(.removed))
        }
        #expect(model.store === store)
        // The session's history records it, and the list on screen no longer names it.
        #expect(model.history.count == 1)
        #expect(model.history.first?.name == "junk")
        #expect(!model.biggest.map(\.name).contains("junk"))
        // What was not asked for stays, on disk and in the tree.
        #expect(FileManager.default.fileExists(atPath: root + "/keep.bin"))
        #expect(model.biggest.map(\.name).contains("keep.bin"))
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }
}
