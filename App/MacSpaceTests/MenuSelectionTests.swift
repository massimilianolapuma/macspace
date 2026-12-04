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

    /// `a` is selected and no cloud item; `b`, with a local copy to remove, is ⌘-clicked and
    /// right-clicked before the store has answered: its menu still offers the removal.
    @Test func aMenuRightAfterASelectClickOffersTheLocalCopyOfTheElementClicked() async throws {
        let (folder, model, a, b, c) = try await scanned()
        _ = await model.toggleSelection(a).value
        // What a refresh would have found: `b` is a cloud file with a local copy.
        model.localCopyIDs = [b]
        #expect(!model.canRemoveLocalCopy(of: a))
        #expect(model.canRemoveLocalCopy(of: b))

        let change = model.toggleSelection(b)
        #expect(model.menuTargets(for: b) == [a, b].sorted())
        #expect(!model.selectionHasLocalCopies)
        #expect(model.canRemoveLocalCopy(of: b))
        // On `a` the menu acts on the same two.
        #expect(model.canRemoveLocalCopy(of: a))
        // An element outside the selection goes by itself.
        #expect(!model.canRemoveLocalCopy(of: c))
        _ = await change.value
        try await settle(model)
        withExtendedLifetime(folder) {}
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

    // MARK: "Archivio › Anteprima"

    @Test func anteprimaRightAfterASelectClickCountsTheElementClicked() async throws {
        let (folder, model, a, b, _) = try await scanned()
        #expect(model.previewTargets.isEmpty)
        // ⌘-click, then ⌘Y before the store has answered: the command is there, on that element.
        let first = model.toggleSelection(a)
        #expect(model.previewTargets == [a])
        _ = await first.value
        _ = await model.toggleSelection(b).value
        #expect(model.previewTargets == [a, b].sorted())
        // On its way out: no longer previewed.
        model.toggleSelection(b)
        #expect(model.previewTargets == [a])
        withExtendedLifetime(folder) {}
    }

    // MARK: A folder and what it holds

    /// A scanned folder with `F/c.bin`, `F/d.bin` and `a.bin`, on a model whose Trash is the test's
    /// and available, and the nodes of `F`, `c.bin` and `a.bin`.
    private func scannedNested() async throws -> (folder: ThrowawayFolder, model: ScanModel, f: NodeID, c: NodeID, a: NodeID) {
        let folder = try ThrowawayFolder()
        for name in ["F/c.bin", "F/d.bin", "a.bin"] { try folder.file(name, bytes: 4096) }
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let (model, _) = try makeModel(trash: FakeTrash(trash: folder.trash))
        model.start(target)
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }
        let store = try #require(model.store)
        let f = try #require(await store.node(atPath: root + "/F"))
        let c = try #require(await store.node(atPath: root + "/F/c.bin"))
        let a = try #require(await store.node(atPath: root + "/a.bin"))
        // The chart draws `c.bin` inside `F`: the model knows which folder is above it.
        try #require(model.segments.contains { $0.node == c && $0.parent == f })
        return (folder, model, f, c, a)
    }

    @Test func theTrashOfAMenuGoesByTheSelectionTheStoreAnswered() async throws {
        let (folder, model, f, c, _) = try await scannedNested()
        _ = await model.toggleSelection(f).value
        #expect(model.selection == [f])

        // ⌘-click on `c.bin` inside the selected folder, then its menu's "Sposta nel Cestino…"
        // before the store has answered. The store keeps `F` alone, so `c.bin` is not selected: its
        // menu moves it alone, never the folder around it.
        model.toggleSelection(c)
        model.requestTrash(menuOn: c)
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.selection == [f])
        #expect(model.pendingTrash == [c])
        withExtendedLifetime(folder) {}
    }

    @Test func theTrashOfAMenuDoesNotWidenToAFolderJustSelectedAroundIt() async throws {
        let (folder, model, f, c, _) = try await scannedNested()
        _ = await model.toggleSelection(c).value

        // ⌘-click on `F`, which takes `c.bin` in, then the menu of `c.bin`.
        model.toggleSelection(f)
        model.requestTrash(menuOn: c)
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.selection == [f])
        #expect(model.pendingTrash == [c])
        withExtendedLifetime(folder) {}
    }

    @Test func theTrashOfAMenuTakesTheSelectionWithAnElementJustSelected() async throws {
        let (folder, model, _, c, a) = try await scannedNested()
        _ = await model.toggleSelection(a).value

        // ⌘-click on `c.bin`, then its menu: both are selected once the store has answered.
        model.toggleSelection(c)
        model.requestTrash(menuOn: c)
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.selection == [a, c])
        #expect(Set(model.pendingTrash ?? []) == [a, c])
        withExtendedLifetime(folder) {}
    }

    @Test func theTrashOfAMenuOnAnElementNotSelectedTakesItAlone() async throws {
        let (folder, model, _, c, a) = try await scannedNested()
        _ = await model.toggleSelection(a).value
        model.requestTrash(menuOn: c)
        try await waitUntil { model.pendingTrash != nil }
        #expect(model.pendingTrash == [c])
        withExtendedLifetime(folder) {}
    }

    @Test func theSelectItemSaysWhatAClickOnItWillFind() async throws {
        let (folder, model, f, c, a) = try await scannedNested()
        #expect(model.selectItem(for: c) == (deselects: false, enabled: true))

        // ⌘-click on `F`, then the menu of `c.bin` inside it before the store has answered:
        // "Seleziona", and not available, as once `F` is selected.
        let selectFolder = model.toggleSelection(f)
        #expect(model.selectItem(for: c) == (deselects: false, enabled: false))
        #expect(model.selectItem(for: f) == (deselects: true, enabled: true))
        _ = await selectFolder.value
        #expect(model.selectItem(for: c) == (deselects: false, enabled: false))

        // ⌘-click on `c.bin` now: the store will refuse it, and the menu already goes by that.
        let refused = model.toggleSelection(c)
        #expect(model.selectItem(for: c) == (deselects: false, enabled: false))
        // Its other items act on it alone, as they will once the answer is in.
        #expect(model.menuTargets(for: c) == [c])
        #expect(await !refused.value)
        #expect(model.selectItem(for: c) == (deselects: false, enabled: false))

        // An element beside the folder, just ⌘-clicked: "Deseleziona", available.
        model.toggleSelection(a)
        #expect(model.selectItem(for: a) == (deselects: true, enabled: true))
        withExtendedLifetime(folder) {}
    }
}
