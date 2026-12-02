import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// What an item menu acts on right after the selection was changed (#47, #83): a ⌘-click reaches
/// the selection only once the store has answered, and a menu opened before that must already
/// count the element clicked. Serialized: each test runs a whole scan on the main actor.
@Suite(.serialized) @MainActor
struct MenuSelectionTests {
    /// A scanned folder of three files, and their nodes.
    private func scanned() async throws -> (folder: ThrowawayFolder, model: ScanModel, a: NodeID, b: NodeID, c: NodeID) {
        let folder = try ThrowawayFolder()
        for name in ["a.bin", "b.bin", "c.bin"] { try folder.file(name, bytes: 4096) }
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let (model, _) = try makeModel()
        model.start(target)
        try await settle(model)
        let store = try #require(model.store)
        let a = try #require(await store.node(atPath: root + "/a.bin"))
        let b = try #require(await store.node(atPath: root + "/b.bin"))
        let c = try #require(await store.node(atPath: root + "/c.bin"))
        return (folder, model, a, b, c)
    }

    @Test func aMenuRightAfterASelectClickCountsTheElementClicked() async throws {
        let (folder, model, a, b, c) = try await scanned()
        _ = await model.toggleSelection(a).value
        #expect(model.selection == [a])

        // ⌘-click on `b`, then a right-click on it before the store has answered.
        let change = model.toggleSelection(b)
        #expect(model.selection == [a])
        #expect(model.menuTargets(for: b) == [a, b].sorted())
        #expect(model.menuSelection == [a, b])
        // "Archivio › Mostra nel Finder" goes by the same selection.
        #expect(model.selectionOrCenter == [a, b].sorted())
        // An element that is not part of it still acts alone.
        #expect(model.menuTargets(for: c) == [c])

        // The store's answer changes nothing of it.
        #expect(await change.value)
        #expect(model.selection == [a, b])
        #expect(model.menuSelection == [a, b])
        #expect(model.menuTargets(for: b) == [a, b].sorted())
        withExtendedLifetime(folder) {}
    }

    @Test func aMenuRightAfterADeselectClickLeavesTheElementOut() async throws {
        let (folder, model, a, b, _) = try await scanned()
        _ = await model.toggleSelection(a).value
        _ = await model.toggleSelection(b).value
        #expect(model.menuTargets(for: b) == [a, b].sorted())

        // ⌘-click on `b` again: it is on its way out.
        let change = model.toggleSelection(b)
        #expect(model.menuTargets(for: b) == [b])
        #expect(model.menuTargets(for: a) == [a])
        #expect(model.selectionOrCenter == [a])
        #expect(await change.value)
        #expect(model.menuTargets(for: b) == [b])
        withExtendedLifetime(folder) {}
    }

    @Test func severalClicksInARowAllCount() async throws {
        let (folder, model, a, b, c) = try await scanned()
        model.toggleSelection(a)
        model.toggleSelection(b)
        let last = model.toggleSelection(c)
        #expect(model.selection.isEmpty)
        #expect(model.menuTargets(for: c) == [a, b, c].sorted())
        // Nothing selected for the menus once every click has been taken back.
        model.clearSelection()
        #expect(model.menuSelection.isEmpty)
        #expect(model.selectionOrCenter == [model.center])
        _ = await last.value
        await model.selectionWork?.value
        #expect(model.selection.isEmpty)
        #expect(model.menuSelection.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func whatTheStoreRefusesLeavesTheMenusWithTheSelectionItAnswers() async throws {
        let (folder, model, a, _, _) = try await scanned()
        _ = await model.toggleSelection(a).value

        // The root is never selected: the store refuses it.
        let change = model.toggleSelection(FileTree.root)
        #expect(await !change.value)
        #expect(model.selection == [a])
        #expect(model.menuSelection == [a])
        #expect(model.menuTargets(for: a) == [a])
        withExtendedLifetime(folder) {}
    }

    @Test func aNewScanForgetsTheSelectionOnItsWay() async throws {
        let (folder, model, a, _, _) = try await scanned()
        model.toggleSelection(a)
        #expect(model.menuSelection == [a])
        // The nodes of the tree before name nothing in the new one.
        model.start(.folder(folder.scanRoot))
        try await settle(model)
        #expect(model.selection.isEmpty)
        #expect(model.menuSelection.isEmpty)
        withExtendedLifetime(folder) {}
    }
}
