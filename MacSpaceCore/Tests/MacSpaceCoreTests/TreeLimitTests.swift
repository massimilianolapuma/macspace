import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

// #65: a scan's tree has a budget (`FileTree.Limits.standard`), well below what its fixed-width
// fields (Int32 node IDs, UInt32 name-arena offsets) address. Past it a folder's entries are left
// out and the folder counts as read in part, instead of trapping. The limits are injected small
// here, so a few entries reach them.

private func entry(_ name: String, _ kind: NodeKind = .file, bytes: UInt64 = 100) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: kind, allocatedSize: kind == .directory ? 0 : bytes, device: 1, inode: 0,
                   linkCount: 1, isMountPoint: false, isDataless: false)
}

private let boundary = ScanBoundary(allowedDevices: [1], excludedPaths: [])

/// The tree's budget: what a scan may hold, well below what its fields can address (typical disks
/// hold 2–10 million nodes and at most a few hundred MB of names).
@Test func standardLimitsAreABudgetBelowTheFieldWidths() {
    #expect(FileTree.Limits.standard == FileTree.Limits(nodes: 100_000_000, nameBytes: 1 << 30))
    #expect(FileTree.Limits.standard.nodes < FileTree.Limits.fieldWidths.nodes)
    #expect(FileTree.Limits.standard.nameBytes < FileTree.Limits.fieldWidths.nameBytes)
    #expect(FileTree.Limits.fieldWidths.nameBytes == Int(UInt32.max))   // `nameEnds` offsets are `UInt32`
}

/// The most nodes `addChild` lets a tree reach is a count a snapshot's decoding accepts, and every
/// ID fits `Int32`.
@Test func treeAndSnapshotAgreeOnTheMostNodes() {
    let most = FileTree.Limits.fieldWidths.nodes
    #expect(FileTree.Storage.accepts(nodeCount: most))
    #expect(!FileTree.Storage.accepts(nodeCount: most + 1))
    #expect(!FileTree.Storage.accepts(nodeCount: 0))
    #expect(most < Int(Int32.max))
}

@Test func treeHasRoomOnlyWithinItsLimits() {
    // The root takes one node and its name's bytes.
    let tree = FileTree(rootName: "r", rootPath: "/r", limits: FileTree.Limits(nodes: 4, nameBytes: 10))
    #expect(tree.hasRoom(nodes: 3, nameBytes: 9))
    #expect(!tree.hasRoom(nodes: 4, nameBytes: 1))
    #expect(!tree.hasRoom(nodes: 1, nameBytes: 10))
    tree.addChild(of: FileTree.root, name: "abc", kind: .file, allocatedSize: 1)
    #expect(tree.hasRoom(nodes: 2, nameBytes: 6))
    #expect(!tree.hasRoom(nodes: 1, nameBytes: 7))
}

@Test func folderWhoseNamesOverflowTheArenaIsLeftOutAndUnverified() async throws {
    // Root "x" (1) + "a" + "b" = 3 bytes of 20: "a"'s 22 bytes of names do not fit, "b"'s 1 does.
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 100, nameBytes: 20))
    let top = await store.insert([entry("a", .directory), entry("b", .directory)], under: FileTree.root,
                                 parentPath: "/x", boundary: boundary)
    #expect(top.isComplete && top.descend.count == 2)
    let a = try #require(await store.node(atPath: "/x/a"))
    let b = try #require(await store.node(atPath: "/x/b"))

    let over = await store.insert([entry("long-name-1"), entry("long-name-2")], under: a, parentPath: "/x/a",
                                  boundary: boundary)
    #expect(!over.isComplete)
    // None of its entries, only its two files' bytes (#85).
    #expect(over.bytes == 200 && over.descend.isEmpty)
    #expect(await store.childCount(of: a) == 0)
    #expect(await store.unverifiedDirectories == [a])

    let fits = await store.insert([entry("f")], under: b, parentPath: "/x/b", boundary: boundary)
    #expect(fits.isComplete && fits.bytes == 100)
    #expect(await store.childCount(of: b) == 1)
    #expect(await store.rootSize() == 300)
    #expect(await store.unverifiedDirectories == [a])
}

@Test func folderWhoseEntriesOverflowTheNodeIDsIsLeftOutAndUnverified() async throws {
    // Root + "a" + "b" = 3 nodes of 5: "a"'s three entries do not fit, "b"'s two do.
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 5, nameBytes: 1_000))
    _ = await store.insert([entry("a", .directory), entry("b", .directory)], under: FileTree.root,
                           parentPath: "/x", boundary: boundary)
    let a = try #require(await store.node(atPath: "/x/a"))
    let b = try #require(await store.node(atPath: "/x/b"))
    let over = await store.insert([entry("1"), entry("2"), entry("3")], under: a, parentPath: "/x/a",
                                  boundary: boundary)
    #expect(!over.isComplete)
    #expect(await store.childCount(of: a) == 0)
    let fits = await store.insert([entry("1"), entry("2")], under: b, parentPath: "/x/b", boundary: boundary)
    #expect(fits.isComplete)
    #expect(await store.childCount(of: b) == 2)
    #expect(await store.unverifiedDirectories == [a])
}

@Test func scanPastTheLimitEndsNormallyWithTheFolderReadInPart() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let kept = try fx.file("small/f", bytes: 10_000)
    for i in 0..<3 { try fx.file("outer/big/name-that-is-twenty-\(i)", bytes: 10_000) }
    // "fx" + "outer" + "small" + "big" + "f" = 16 bytes fit in 40; big's 3 × 21 do not.
    let now = UInt32(time(nil))
    let store = ScanStore(rootName: "fx", rootPath: fx.root.path, home: fx.root.path, now: now,
                          history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 1_000, nameBytes: 40))
    let summary = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path)).scan(into: store)

    #expect(!summary.wasCancelled)
    #expect(summary.partlyRead == 1 && summary.unreadable == 0)
    #expect(summary.files == 1)   // only what the tree holds
    let allocated = try #require(try kept.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        .totalFileAllocatedSize)
    // The folder left out keeps its three files' bytes, without their names (#85).
    #expect(summary.totalSize == 4 * UInt64(allocated))
    let outer = try #require(await store.node(atPath: fx.root.path + "/outer"))
    let big = try #require(await store.node(atPath: fx.root.path + "/outer/big"))
    #expect(await store.node(atPath: fx.root.path + "/small/f") != nil)
    #expect(await store.childCount(of: big) == 0)
    #expect(await store.unverifiedDirectories == [big])
    #expect(await store.row(outer)?.size == 3 * UInt64(allocated))

    // The Trash treats the folder, and every folder holding it, as not fully seen.
    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    let actions = RecordingDiskActions(trash: bin.root.path)
    for folder in [outer, big] {   // one at a time: a folder below another selected one goes with it
        let outcome = await store.trash([folder], actions: actions, packages: FakePackageProbe(packages: []),
                                        openFiles: { OpenFileSet(paths: []) }, expectedVerdicts: nil)
        #expect(outcome.skipped.map(\.node) == [folder])
        #expect(outcome.skipped.map(\.reason) == [.containsUnverified])
    }
    #expect(actions.moved.isEmpty)
}
