import Foundation
import Testing
@testable import MacSpaceCore

/// The rows a clicked "altri" stood for, lit for a moment in the largest-items list (#55, #83):
/// each flash ends with its own timer only, and only what "altri" stood for lights up.

private func rows(sizes: [UInt64]) -> [NodeRow] {
    sizes.enumerated().map {
        NodeRow(id: NodeID($0.offset), name: "f\($0.offset)", size: $0.element, kind: .file, flags: [], hasChildren: false)
    }
}

/// `flash.end(number)`, outside `#expect` (it mutates).
private func ended(_ flash: inout MergedFlash, _ number: Int) -> Bool {
    flash.end(number)
}

@Test func mergedFlashEndsWithItsTimer() {
    var flash = MergedFlash()
    #expect(flash.first == nil)
    let number = flash.start(from: 5)
    #expect(flash.first == 5)
    #expect(ended(&flash, number) == true)
    #expect(flash.first == nil)
    // A timer never ends anything twice.
    #expect(ended(&flash, number) == false)
}

@Test func mergedFlashStartedAgainRunsItsFullTime() {
    var flash = MergedFlash()
    let first = flash.start(from: 5)
    // The same "altri" clicked again while its rows are lit.
    let second = flash.start(from: 5)
    // The first click's timer runs out: the second flash is not its to end.
    #expect(ended(&flash, first) == false)
    #expect(flash.first == 5)
    #expect(ended(&flash, second) == true)
    #expect(flash.first == nil)
}

@Test func mergedFlashOfAnotherAltriIsNotEndedByTheFirstTimer() {
    var flash = MergedFlash()
    let first = flash.start(from: 5)
    let second = flash.start(from: 9)
    #expect(flash.first == 9)
    #expect(ended(&flash, first) == false)
    #expect(flash.first == 9)
    #expect(ended(&flash, second) == true)
}

@Test func mergedFlashStoppedIgnoresItsTimer() {
    var flash = MergedFlash()
    let old = flash.start(from: 5)
    // The list was reset (another folder, "Mostra meno"), then the same index lit again.
    flash.stop()
    #expect(flash.first == nil)
    let new = flash.start(from: 5)
    #expect(ended(&flash, old) == false)
    #expect(flash.first == 5)
    #expect(ended(&flash, new) == true)
}

@Test func mergedFlashLightsTheRowsFromItsFirst() {
    var flash = MergedFlash()
    let list = rows(sizes: [900, 800, 30, 20, 10])
    #expect(flash.lit(in: list).isEmpty)
    _ = flash.start(from: 2)
    #expect(flash.lit(in: list) == [2, 3, 4])
    // Rows not loaded yet light up as they come.
    #expect(flash.lit(in: Array(list.prefix(2))).isEmpty)
    #expect(flash.lit(in: Array(list.prefix(3))) == [2])
}

@Test func mergedFlashLeavesEmptyItemsDark() {
    // Empty items are neither drawn nor merged: "altri" never stands for them.
    var flash = MergedFlash()
    _ = flash.start(from: 2)
    #expect(flash.lit(in: rows(sizes: [900, 800, 30, 20, 0, 0])) == [2, 3])
}

private func file(_ name: String, size: UInt64) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: .file, allocatedSize: size, device: 1, inode: 0, linkCount: 1,
                   isMountPoint: false, isDataless: false)
}

/// The list and the charts agree: the lit rows are exactly the items "altri" counts, and the
/// empty ones sit after them, at the list's tail.
@Test func mergedFlashLightsWhatAltriCounts() async throws {
    let entries = [file("big", size: 4096 * 100_000)]
        + (0..<6).map { file("small\($0)", size: 4096) }
        + (0..<3).map { file("empty\($0)", size: 0) }
    let store = ScanStore(rootName: "r", rootPath: "/r", home: "/nonexistent")
    _ = await store.insert(entries, under: FileTree.root, parentPath: "/r",
                           boundary: ScanBoundary(allowedDevices: [1], excludedPaths: []))
    let page = await store.childPage(of: FileTree.root, offset: 0, limit: 100)
    #expect(page.rows.suffix(3).map(\.name) == ["empty0", "empty1", "empty2"])

    let segments = await store.sunburst(center: FileTree.root, depth: 1)
    let other = try #require(segments.first { $0.node == nil })
    var flash = MergedFlash()
    _ = flash.start(from: segments.count { $0.node != nil })
    #expect(flash.lit(in: page.rows).count == other.otherCount)
    #expect(flash.lit(in: page.rows) == Set(page.rows.filter { $0.name.hasPrefix("small") }.map(\.id)))

    let tiles = await store.treemap(center: FileTree.root, width: 400, height: 300, depth: 1)
    let otherTile = try #require(tiles.first { $0.node == nil })
    _ = flash.start(from: tiles.count { $0.node != nil })
    #expect(flash.lit(in: page.rows).count == otherTile.otherCount)
}
