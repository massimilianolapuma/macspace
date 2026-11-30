import Foundation
import Testing
@testable import MacSpaceCore

/// Pages of a folder's children for the largest-items list's "Mostra tutti" (#55).

private let boundary = ScanBoundary(allowedDevices: [1], excludedPaths: [])

private func file(_ name: String, size: UInt64) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: .file, allocatedSize: size, device: 1, inode: 0, linkCount: 1,
                   isMountPoint: false, isDataless: false)
}

/// A store whose root holds `entries`.
private func store(_ entries: [DirectoryEntry]) async -> ScanStore {
    let store = ScanStore(rootName: "r", rootPath: "/r", home: "/nonexistent")
    _ = await store.insert(entries, under: FileTree.root, parentPath: "/r", boundary: boundary)
    return store
}

@Test func childPageFollowsChildrenOrder() async {
    let s = await store((0..<1203).map { file("f\($0)", size: UInt64(4096 * (1 + $0))) })
    let expected = await s.rows(childrenOf: FileTree.root, limit: .max).map(\.name)
    var names: [String] = []
    for offset in [0, 500, 1000] {
        let page = await s.childPage(of: FileTree.root, offset: offset, limit: 500)
        #expect(page.total == 1203)
        names += page.rows.map(\.name)
    }
    #expect(names == expected)
    #expect(await s.childPage(of: FileTree.root, offset: 1000, limit: 500).rows.count == 203)
    #expect(await s.childCount(of: FileTree.root) == 1203)
}

@Test func childPageFirstRowsMatchBiggest() async {
    let s = await store((0..<300).map { file("f\($0)", size: UInt64(4096 * (1 + $0 % 37))) })
    let page = await s.childPage(of: FileTree.root, offset: 0, limit: 20)
    #expect(page.rows.map(\.id) == (await s.rows(childrenOf: FileTree.root, limit: 20)).map(\.id))
}

@Test func childPageCarriesVerdicts() async throws {
    let s = await store((0..<50).map { file("f\($0)", size: 4096) })
    let page = await s.childPage(of: FileTree.root, offset: 0, limit: 50)
    for row in page.rows {
        #expect(row.safety == (try #require(page.verdicts[row.id])).level)
    }
}

@Test func childPageOutOfRangeIsEmpty() async {
    let s = await store((0..<1203).map { file("f\($0)", size: 4096) })
    let past = await s.childPage(of: FileTree.root, offset: 5000, limit: 500)
    #expect(past.rows.isEmpty && past.total == 1203)
    let unknown = await s.childPage(of: 999_999, offset: 0, limit: 500)
    #expect(unknown.rows.isEmpty && unknown.total == 0)
}

@Test func childPageAfterChangeReflectsIt() async {
    let s = await store((0..<600).map { file("f\($0)", size: 4096) })
    _ = await s.childPage(of: FileTree.root, offset: 0, limit: 500)
    _ = await s.insert([file("big", size: 1 << 30)], under: FileTree.root, parentPath: "/r", boundary: boundary)
    let page = await s.childPage(of: FileTree.root, offset: 0, limit: 500)
    #expect(page.rows.first?.name == "big")
    #expect(page.total == 601)
}

// MARK: - "altri" stands for the tail of the list

/// One big file and 2,000 one-block files of equal size, distinct names.
private func mergingStore() async -> ScanStore {
    await store([file("big", size: 1 << 30)] + (0..<2000).map { file(String(format: "s%04d", 1999 - $0), size: 4096) })
}

@Test func sunburstDrawnSiblingsArePrefixOfChildren() async {
    let s = await mergingStore()
    let segments = await s.snapshot(center: FileTree.root, chart: .sunburst(depth: 1), biggestLimit: 0).segments
    let drawn = segments.filter { $0.parent == FileTree.root }.compactMap(\.node)
    #expect(segments.contains { $0.node == nil })
    let children = await s.rows(childrenOf: FileTree.root, limit: .max).map(\.id)
    #expect(drawn == Array(children.prefix(drawn.count)))
}

@Test func treemapDrawnSiblingsArePrefixOfChildren() async {
    let s = await mergingStore()
    let tiles = await s.snapshot(center: FileTree.root, chart: .treemap(width: 800, height: 600, depth: 1),
                                 biggestLimit: 0).tiles
    let drawn = tiles.filter { $0.parent == FileTree.root }.compactMap(\.node)
    #expect(tiles.contains { $0.node == nil })
    let children = await s.rows(childrenOf: FileTree.root, limit: .max).map(\.id)
    #expect(Set(drawn) == Set(children.prefix(drawn.count)))
}

// MARK: - Scale (run with MACSPACE_PERF=1)

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACSPACE_PERF"] == "1"))
func childPageMillionChildren() async {
    let s = ScanStore(rootName: "r", rootPath: "/r", home: "/nonexistent")
    for chunk in stride(from: 0, to: 1_000_000, by: 50_000) {
        _ = await s.insert((chunk..<chunk + 50_000).map { file("f\($0)", size: UInt64(4096 * (1 + $0 % 977))) },
                           under: FileTree.root, parentPath: "/r", boundary: boundary)
    }
    let clock = ContinuousClock()
    var first = ChildPage(rows: [], verdicts: [:], total: 0, revision: 0)
    let cold = await clock.measure { first = await s.childPage(of: FileTree.root, offset: 0, limit: 500) }
    let warm = await clock.measure { _ = await s.childPage(of: FileTree.root, offset: 500, limit: 500) }
    print("childPage 1M: first page \(cold), next page \(warm)")
    #expect(first.total == 1_000_000 && first.rows.count == 500)
    // Timed in an optimized build only (`swift test -c release`): a debug sort of a million names
    // takes seconds. Measured 2026-11-30: first page 167 ms, next page 1.4 ms.
    #if !DEBUG
    #expect(cold < .milliseconds(500), "first page took \(cold)")
    #expect(warm < .milliseconds(50), "next page took \(warm)")
    #endif
}

@Test func snapshotCountsTheCentersChildren() async {
    let s = await store((0..<45).map { file("f\($0)", size: 4096) })
    let snapshot = await s.snapshot(center: FileTree.root, chart: .sunburst(depth: 1), biggestLimit: 20)
    #expect(snapshot.biggest.count == 20)
    #expect(snapshot.childCount == 45)
}

@Test func treemapBudgetTiesArePrefixOfChildren() async {
    // 2,000 equal files, inserted in reverse name order: the family budget (1,200 tiles) cuts
    // through a tie, which must keep the first of the list's order (final review C1).
    let s = await store((0..<2000).map { file(String(format: "s%04d", 1999 - $0), size: 4096) })
    let tiles = await s.snapshot(center: FileTree.root, chart: .treemap(width: 800, height: 600, depth: 1),
                                 biggestLimit: 0).tiles
    let drawn = tiles.filter { $0.parent == FileTree.root }.compactMap(\.node)
    #expect(drawn.count == 1200 && tiles.contains { $0.node == nil })
    let children = await s.rows(childrenOf: FileTree.root, limit: .max).map(\.id)
    #expect(Set(drawn) == Set(children.prefix(drawn.count)))
}

@Test func childPageAfterTrashingAnEmptyChildDropsIt() async throws {
    // A 0-byte child moved to the Trash changes neither the node count nor the folder's size
    // (final review I2): the cached order must still see it.
    let s = await store([file("empty", size: 0)] + (0..<30).map { file("f\($0)", size: 4096) })
    let before = await s.childPage(of: FileTree.root, offset: 0, limit: 100)
    let empty = try #require(before.rows.first { $0.name == "empty" })
    await s.removeNode(empty.id)
    let after = await s.childPage(of: FileTree.root, offset: 0, limit: 100)
    #expect(!after.rows.contains { $0.id == empty.id })
    #expect(after.total == 30)
    #expect(after.revision != before.revision)
}

private extension ScanStore {
    /// What a move to the Trash does to the tree, without the disk.
    func removeNode(_ id: NodeID) { tree.remove(id) }
}

@Test func snapshotRevisionMatchesPagesAndMovesWithTheTree() async {
    let s = await store((0..<30).map { file("f\($0)", size: 4096) })
    let before = await s.snapshot(center: FileTree.root, chart: .sunburst(depth: 1), biggestLimit: 20)
    #expect(before.revision == (await s.childPage(of: FileTree.root, offset: 0, limit: 1)).revision)
    _ = await s.insert([file("new", size: 4096)], under: FileTree.root, parentPath: "/r", boundary: boundary)
    let after = await s.snapshot(center: FileTree.root, chart: .sunburst(depth: 1), biggestLimit: 20)
    #expect(after.revision != before.revision)
}
