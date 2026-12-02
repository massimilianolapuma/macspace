import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// The largest-items list around "Mostra tutti" and a click on "altri" (#55, #83): the rows a
/// clicked "altri" lights up and for how long, what "Mostra meno" leaves behind, and what the
/// list is once its folder has no more children than it shows anyway. Serialized: each test runs
/// a whole scan on the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct ListTests {
    /// One allocation block: the smallest file that is not empty.
    private static let block = 4096

    /// A folder of `count` files `f00`, `f01`, … from the largest down, each large enough to be
    /// drawn in the chart.
    private func wideFolder(_ count: Int = 25) throws -> (folder: ThrowawayFolder, target: ScanTarget, root: String) {
        let folder = try ThrowawayFolder()
        for index in 0..<count {
            try folder.file(String(format: "f%02d.bin", index), bytes: (count - index) * Self.block)
        }
        let target = ScanTarget.folder(folder.scanRoot)
        return (folder, target, ScanModel.root(of: target).path)
    }

    /// `big.bin`, then `small` files of one block each, too small beside it to be drawn (the
    /// chart merges them into "altri"), and `empty` files of no bytes, below `rel` in `folder`.
    private func mergedFiles(in folder: ThrowawayFolder, below rel: String = "", small: Int, empty: Int) throws {
        try folder.file(rel + "big.bin", bytes: 16 << 20)
        for index in 0..<small { try folder.file(rel + String(format: "small%02d.bin", index), bytes: Self.block) }
        for index in 0..<empty { try folder.file(rel + String(format: "empty%02d.bin", index), bytes: 0) }
    }

    /// Scans `target` to its end.
    private func scan(_ target: ScanTarget, with model: ScanModel) async throws {
        model.start(target)
        try await settle(model)
    }

    /// A click on the "altri" of the folder shown, as the charts send it.
    private func clickAltri(_ model: ScanModel) throws {
        let center = model.center
        try #require(model.segments.contains { $0.parent == center && $0.node == nil }, "no \"altri\" to click")
        model.showMerged(parent: center, drawnSiblings: model.segments.count { $0.parent == center && $0.node != nil })
    }

    private func names(_ ids: Set<NodeID>, in model: ScanModel) -> [String] {
        model.shownRows.filter { ids.contains($0.id) }.map(\.name)
    }

    // MARK: The flash of a clicked "altri"

    @Test func aSecondClickOnAltriLightsItsRowsForTheFullTime() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, small: 25, empty: 0)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(.folder(folder.scanRoot), with: model)

        try clickAltri(model)
        try await waitUntil { pauses.started == 1 }
        #expect(model.litRows.count == 25)
        // The same "altri" again, while its rows are still lit.
        try clickAltri(model)
        try await waitUntil { pauses.started == 2 }
        #expect(pauses.asked == [ScanModel.mergedFlashTime, ScanModel.mergedFlashTime])

        // The first click's time runs out (`end` runs what the model does then): the second
        // click's rows stay lit.
        pauses.end(0)
        #expect(model.litRows.count == 25)
        // They go out with their own.
        pauses.end(1)
        #expect(model.litRows.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func mostraMenoPutsTheLitRowsOutAndTheNextFlashRunsItsFullTime() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, small: 25, empty: 0)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(.folder(folder.scanRoot), with: model)

        try clickAltri(model)
        try await waitUntil { pauses.started == 1 }
        #expect(model.litRows.count == 25)
        // "Mostra meno" while they are lit: the rows still shown go dark at once.
        model.collapseList()
        #expect(model.shownRows.count == ScanModel.biggestLimit)
        #expect(model.litRows.isEmpty)
        #expect(model.listScrollTarget == nil)

        // The same "altri" again: the first click's time, still running, is not this flash's.
        try clickAltri(model)
        try await waitUntil { pauses.started == 2 }
        #expect(model.litRows.count == 25)
        pauses.end(0)
        #expect(model.litRows.count == 25)
        pauses.end(1)
        #expect(model.litRows.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func openingAnotherFolderPutsTheLitRowsOut() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, small: 25, empty: 0)
        try folder.file("sub/inside.bin", bytes: Self.block)
        let target = ScanTarget.folder(folder.scanRoot)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(target, with: model)
        let store = try #require(model.store)
        let sub = try #require(await store.node(atPath: ScanModel.root(of: target).path + "/sub"))

        try clickAltri(model)
        try await waitUntil { pauses.started == 1 }
        #expect(!model.litRows.isEmpty)
        // Before the folder's own rows land, the rows still on screen are dark already.
        model.drill(into: sub)
        #expect(model.litRows.isEmpty)
        #expect(!model.listExpanded)
        await model.refreshViews()
        #expect(model.litRows.isEmpty)
        // The time of the flash left behind changes nothing where the user is now.
        pauses.end(0)
        #expect(model.litRows.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func altriLightsOnlyTheItemsItStandsFor() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, small: 25, empty: 3)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(.folder(folder.scanRoot), with: model)

        try clickAltri(model)
        try await waitUntil { pauses.started == 1 }
        // The empty files are in the list, at its tail, after everything "altri" stands for.
        #expect(model.shownRows.count == 29)
        #expect(model.shownRows.suffix(3).map(\.name) == ["empty00.bin", "empty01.bin", "empty02.bin"])
        // "altri" never stood for them: they stay dark.
        #expect(names(model.litRows, in: model) == (0..<25).map { String(format: "small%02d.bin", $0) })
        #expect(model.listScrollTarget == model.shownRows.first { $0.name == "small00.bin" }?.id)
        withExtendedLifetime(folder) {}
    }

    // MARK: "Mostra meno"

    @Test func mostraMenoEndsTheSpotlightOnARowItHides() async throws {
        let (folder, target, _) = try wideFolder()
        let (model, _) = try makeModel()
        try await scan(target, with: model)
        model.expandList()
        try await waitUntil { model.listRows.count == 25 }

        // The pointer over a row past the largest few: its element is hovered and spotlit.
        let hidden = model.listRows[22].id
        model.hoverListRow(hidden, true)
        #expect(model.spotlight == [hidden])
        #expect(model.hoveredNode == hidden)
        // The row goes without the pointer leaving it: nothing is left pointing at it.
        model.collapseList()
        #expect(model.shownRows.count == ScanModel.biggestLimit)
        #expect(model.listFocus == nil)
        #expect(model.spotlight.isEmpty)
        #expect(model.hoveredNode == nil)
        withExtendedLifetime(folder) {}
    }

    @Test func mostraMenoKeepsTheSpotlightOnARowStillShown() async throws {
        let (folder, target, _) = try wideFolder()
        let (model, _) = try makeModel()
        try await scan(target, with: model)
        model.expandList()
        try await waitUntil { model.listRows.count == 25 }

        let kept = model.listRows[3].id
        model.hoverListRow(kept, true)
        model.collapseList()
        #expect(model.shownRows.contains { $0.id == kept })
        #expect(model.spotlight == [kept])
        #expect(model.hoveredNode == kept)
        withExtendedLifetime(folder) {}
    }

    // MARK: A folder with no more children than the list shows anyway

    @Test func theListIsNoLongerExpandedOnceItsFolderHasFewChildren() async throws {
        let (folder, target, root) = try wideFolder()
        let (model, _) = try makeModel(trash: FakeTrash(trash: folder.trash))
        try await scan(target, with: model)
        try await waitUntil { model.trashUnavailableReason == nil }
        model.expandList()
        try await waitUntil { model.listRows.count == 25 }
        #expect(model.canExpandList)

        // Six of the 25 go to the Trash: 19 are left, all of them among the largest few.
        let store = try #require(model.store)
        var ids: [NodeID] = []
        for index in 19..<25 {
            ids.append(try #require(await store.node(atPath: root + String(format: "/f%02d.bin", index))))
        }
        let check = await model.trashVerdicts(ids)
        try #require(Set(check.allowed) == Set(ids))
        let outcome = await model.trash(ids, expectedVerdicts: check.verdicts, keeping: nil)
        try #require(outcome.moved.count == 6)

        // Nothing more to show or to hide: no foot, and no expanded list left behind it.
        #expect(model.biggestTotal == 19)
        #expect(!model.canExpandList)
        #expect(!model.listExpanded)
        #expect(model.listRows.isEmpty)
        #expect(model.shownRows.map(\.name) == (0..<19).map { String(format: "f%02d.bin", $0) })
        withExtendedLifetime(folder) {}
    }

    @Test func analizzaKeepsTheListExpandedOnlyWhileThereIsMoreToShow() async throws {
        let (folder, target, root) = try wideFolder()
        let (model, _) = try makeModel(history: FakeChangeHistory(answer: .folders([root])))
        try await scan(target, with: model)
        model.expandList()
        try await waitUntil { model.listRows.count == 25 }

        // Two files gone from the disk: 23 left, still more than the largest few.
        try folder.remove("f23.bin")
        try folder.remove("f24.bin")
        model.open(target, scanIfMissing: true)
        try await settle(model)
        try await waitUntil { model.listRows.count == 23 }
        #expect(model.listExpanded)
        #expect(model.canExpandList)

        // Four more: 19 left. The list shows them all without being expanded.
        for index in 19..<23 { try folder.remove(String(format: "f%02d.bin", index)) }
        model.open(target, scanIfMissing: true)
        try await settle(model)
        #expect(model.biggestTotal == 19)
        #expect(!model.listExpanded)
        #expect(model.listRows.isEmpty)
        #expect(model.shownRows.count == 19)
        withExtendedLifetime(folder) {}
    }

    @Test func aNewScanStartsWithoutTheLastFoldersCount() async throws {
        let (folder, target, _) = try wideFolder()
        let other = try ThrowawayFolder()
        try other.file("one.bin", bytes: Self.block)
        let otherTarget = ScanTarget.folder(other.scanRoot)
        // The second scan is held at its first read: nothing of it has landed yet.
        let reads = GatedListing(path: ScanModel.root(of: otherTarget).path, armed: false)
        defer { reads.gate.open() }
        let (model, _) = try makeModel(listing: { reads.wrap($0) })
        try await scan(target, with: model)
        #expect(model.canExpandList)

        reads.arm()
        model.start(otherTarget)
        try await waitUntil { reads.gate.asked }
        // An empty list, and no "Mostra tutti (25)" of the folder before under it.
        #expect(model.biggest.isEmpty)
        #expect(model.biggestTotal == 0)
        #expect(!model.canExpandList)
        reads.gate.open()
        try await settle(model)
        #expect(!reads.gate.timedOut)
        #expect(model.biggestTotal == 1)
        withExtendedLifetime((folder, other)) {}
    }

    @Test func altriInAFolderOfFewChildrenLightsItsRowsWithoutExpandingTheList() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, small: 5, empty: 1)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(.folder(folder.scanRoot), with: model)
        #expect(!model.canExpandList)

        try clickAltri(model)
        try await waitUntil { pauses.started == 1 }
        #expect(names(model.litRows, in: model) == (0..<5).map { String(format: "small%02d.bin", $0) })
        #expect(model.listScrollTarget == model.shownRows.first { $0.name == "small00.bin" }?.id)
        // The list already shows every child: it is not expanded, now or later.
        #expect(!model.listExpanded)
        await model.refreshViews()
        #expect(!model.listExpanded)
        #expect(model.litRows.count == 5)

        pauses.end(0)
        #expect(model.litRows.isEmpty)
        withExtendedLifetime(folder) {}
    }

    @Test func altriOfAnotherFolderOfFewChildrenOpensItAndLightsItsRows() async throws {
        let folder = try ThrowawayFolder()
        try mergedFiles(in: folder, below: "sub/", small: 5, empty: 1)
        try folder.file("beside.bin", bytes: Self.block)
        let target = ScanTarget.folder(folder.scanRoot)
        let pauses = HeldPauses()
        defer { pauses.endAll() }
        let (model, _) = try makeModel(pauses: pauses)
        try await scan(target, with: model)
        let store = try #require(model.store)
        let sub = try #require(await store.node(atPath: ScanModel.root(of: target).path + "/sub"))

        // The "altri" of `sub`, drawn in the second ring: one of its children is drawn (`big.bin`).
        try #require(model.segments.contains { $0.parent == sub && $0.node == nil })
        model.showMerged(parent: sub, drawnSiblings: model.segments.count { $0.parent == sub && $0.node != nil })
        try await waitUntil { pauses.started == 1 && model.breadcrumb.last?.id == sub && !model.listExpanded }
        #expect(model.center == sub)
        #expect(names(model.litRows, in: model) == (0..<5).map { String(format: "small%02d.bin", $0) })
        #expect(model.listRows.isEmpty)
        // One flash only, whichever of the folder's rows and its views landed first.
        await model.refreshViews()
        #expect(pauses.started == 1)
        #expect(model.litRows.count == 5)
        withExtendedLifetime(folder) {}
    }
}
