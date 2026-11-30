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
