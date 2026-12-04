import Darwin
import Foundation
import Synchronization
import Testing
@testable import MacSpaceCore

// #85: a folder left out of the tree for lack of room (#65) reads as partly read, like every folder
// counted in `ScanSummary.partlyRead`: it carries `.partlyRead`, keeps its direct files' bytes
// (sizes only: no node, no name), and survives a snapshot. Once the tree is full, the folders
// still queued are not read at all.

private func entry(_ name: String, _ kind: NodeKind = .file, bytes: UInt64 = 100, links: UInt32 = 1,
                   inode: UInt64 = 0) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: kind, allocatedSize: kind == .directory ? 0 : bytes, device: 1, inode: inode,
                   linkCount: links, isMountPoint: false, isDataless: false, modificationTime: 1_600_000_000)
}

private let boundary = ScanBoundary(allowedDevices: [1], excludedPaths: [])

/// The paths a scan read, in order.
private final class ReadLog: Sendable {
    private let paths = Mutex<[String]>([])
    func add(_ path: String) { paths.withLock { $0.append(path) } }
    var all: [String] { paths.withLock { $0 } }
}

/// Scans `listings` (by path) into `store`, one read at a time unless told otherwise, recording
/// every path read in `reads`.
private func scan(_ listings: [String: DirectoryListing], into store: ScanStore, reads: ReadLog = ReadLog(),
                  maxConcurrency: Int = 1,
                  progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> ScanSummary {
    await Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: maxConcurrency,
                  listing: { request throws(DirectoryReadError) in
        reads.add(request.path)
        guard let listing = listings[request.path] else { throw .notFound }
        return listing
    }).scan(into: store, progress: progress)
}

private func listing(_ entries: DirectoryEntry...) -> DirectoryListing {
    DirectoryListing(entries: entries, isComplete: true)
}

private func flags(_ store: ScanStore, _ path: String) async throws -> NodeFlags {
    let id = try #require(await store.node(atPath: path), "\(path)")
    return try #require(await store.row(id)).flags
}

// MARK: - The mark

@Test func readGapIsUnreadableBeforePartlyRead() {
    #expect(ReadGap(flags: []) == nil)
    #expect(ReadGap(flags: [.package, .dataless, .mountPoint, .insidePackage, .hardLinkDuplicate, .removed]) == nil)
    #expect(ReadGap(flags: .unreadable) == .unreadable)
    #expect(ReadGap(flags: [.partlyRead, .package]) == .partlyRead)
    #expect(ReadGap(flags: [.unreadable, .partlyRead]) == .unreadable)
}

@Test func folderLeftOutForRoomIsMarkedPartlyRead() async throws {
    // Root "x" (1) + "a" + "b" = 3 bytes of 20: "a"'s 22 bytes of names do not fit, "b"'s 1 does.
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 100, nameBytes: 20))
    _ = await store.insert([entry("a", .directory), entry("b", .directory)], under: FileTree.root,
                           parentPath: "/x", boundary: boundary)
    let a = try #require(await store.node(atPath: "/x/a"))
    let b = try #require(await store.node(atPath: "/x/b"))
    _ = await store.insert([entry("long-name-1"), entry("long-name-2")], under: a, parentPath: "/x/a",
                           boundary: boundary)
    _ = await store.insert([entry("f")], under: b, parentPath: "/x/b", boundary: boundary)

    #expect(try await flags(store, "/x/a").contains(.partlyRead))
    #expect(try await !flags(store, "/x/b").contains(.partlyRead))
    #expect(try await !flags(store, "/x").contains(.partlyRead))
}

/// Every folder counted in `partlyRead` carries the mark, so the count and the rows agree: one
/// whose listing the file system gave incomplete too.
@Test func incompleteListingIsMarkedPartlyRead() async throws {
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory), entry("b", .directory)),
        "/x/a": DirectoryListing(entries: [entry("f")], isComplete: false),
        "/x/b": listing(entry("g")),
    ]
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil))
    let summary = await scan(listings, into: store)
    #expect(summary.partlyRead == 1)
    #expect(try await flags(store, "/x/a").contains(.partlyRead))
    #expect(try await !flags(store, "/x/b").contains(.partlyRead))
    // What was read of it is kept.
    #expect(await store.node(atPath: "/x/a/f") != nil)
}

// MARK: - Its bytes

@Test func folderLeftOutForRoomKeepsItsDirectFilesBytesWithoutNames() async throws {
    let store = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: 1_700_000_000,
                          history: FakeChangeHistory(start: nil), limits: FileTree.Limits(nodes: 100, nameBytes: 20))
    _ = await store.insert([entry("a", .directory)], under: FileTree.root, parentPath: "/x", boundary: boundary)
    let a = try #require(await store.node(atPath: "/x/a"))
    let before = await store.treeSize()

    let over = await store.insert([
        entry("holiday-film-1.mov", bytes: 300), entry("holiday-film-2.mov", bytes: 200),
        entry("notes.txt", bytes: 50), entry("subfolder", .directory),
        // Multiply linked: without a node, its other links could not be told from it.
        entry("linked.mov", bytes: 7_000, links: 2, inode: 9),
    ], under: a, parentPath: "/x/a", boundary: boundary)

    #expect(!over.isComplete && over.descend.isEmpty)
    #expect(over.bytes == 550)
    #expect(await store.treeSize() == before)   // no node, no name
    #expect(await store.childCount(of: a) == 0)
    let row = try #require(await store.row(a))
    #expect(row.size == 550 && !row.hasChildren && row.category == .video && row.lastUsed == 0)
    #expect(row.ageBucket == .unknown)
    #expect(await store.rootSize() == 550)
    for folder in [a, FileTree.root] {
        #expect(await store.categoryTotals(of: folder) == [.video: 500, .document: 50])
        // Ages are not kept: a snapshot rebuilds them from the files it holds.
        #expect(await store.ageTotals(of: folder) == [.unknown: 550])
    }
    #expect(await store.hardLinkPaths().isEmpty)
}

@Test func treeTakesBackUnlistedBytesWithTheirFolder() {
    let tree = FileTree(rootName: "r", rootPath: "/r", now: 1_700_000_000)
    let outer = tree.addChild(of: FileTree.root, name: "outer", kind: .directory, allocatedSize: 0)
    let left = tree.addChild(of: outer, name: "left", kind: .directory, allocatedSize: 0)
    tree.addChild(of: outer, name: "f.zip", kind: .file, allocatedSize: 40, category: .archive, lastUsed: 1_699_999_000)
    tree.addUnlisted([.video: 500, .document: 50], to: left)
    #expect(tree.size(left) == 550 && tree.size(outer) == 590 && tree.size(FileTree.root) == 590)
    #expect(tree.categoryTotals(outer) == [.video: 500, .document: 50, .archive: 40])
    #expect(tree.ageTotals(outer) == [.unknown: 550, .lastMonth: 40])

    tree.remove(left)
    #expect(tree.size(outer) == 40 && tree.size(FileTree.root) == 40)
    #expect(tree.categoryTotals(FileTree.root) == [.archive: 40])
    #expect(tree.ageTotals(FileTree.root) == [.lastMonth: 40])
}

// MARK: - The scan

@Test func scanStopsReadingOnceTheTreeIsFull() async throws {
    // Root + a, b, c, d = 5 nodes of 6: "d", read first (the last queued), fills the tree.
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory), entry("b", .directory), entry("c", .directory), entry("d", .directory)),
        "/x/a": listing(entry("1")), "/x/b": listing(entry("2")), "/x/c": listing(entry("3")),
        "/x/d": listing(entry("f")),
    ]
    let reads = ReadLog()
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 6, nameBytes: 1_000))
    let summary = await scan(listings, into: store, reads: reads)

    #expect(reads.all == ["/x", "/x/d"])
    #expect(!summary.wasCancelled)
    #expect(summary.partlyRead == 3 && summary.unreadable == 0)
    #expect(summary.files == 1 && summary.directories == 4 && summary.totalSize == 100)
    for name in ["a", "b", "c"] {
        #expect(try await flags(store, "/x/\(name)").contains(.partlyRead), "\(name)")
    }
    #expect(try await !flags(store, "/x/d").contains(.partlyRead))
    #expect(await store.unverifiedPaths() == ["/x/a", "/x/b", "/x/c"])
}

/// The listing that fills the tree queues folders too: none of them is read, however many reads
/// the scan may have in flight.
@Test func foldersQueuedByTheListingThatFillsTheTreeAreNotRead() async throws {
    // Root + a + b = 3 nodes of 3.
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory), entry("b", .directory)),
        "/x/a": listing(entry("1")), "/x/b": listing(entry("2")),
    ]
    let reads = ReadLog()
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 3, nameBytes: 1_000))
    let summary = await scan(listings, into: store, reads: reads, maxConcurrency: 8)

    #expect(reads.all == ["/x"])
    #expect(summary.partlyRead == 2 && summary.unreadable == 0 && !summary.wasCancelled)
    #expect(summary.files == 0 && summary.directories == 2 && summary.totalSize == 0)
    #expect(try await flags(store, "/x/a").contains(.partlyRead))
    #expect(try await flags(store, "/x/b").contains(.partlyRead))
    #expect(try await !flags(store, "/x").contains(.partlyRead))
    #expect(await store.unverifiedPaths() == ["/x/a", "/x/b"])
}

/// One folder that does not fit is not a full tree: a smaller one may still fit (#65), so the
/// scan reads on until nothing can.
@Test func scanReadsOnAfterAFolderThatDoesNotFitUntilTheTreeIsFull() async throws {
    // Root + a, b, c, d = 5 nodes of 6: "d"'s two files do not fit, "c"'s one does and fills the tree.
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory), entry("b", .directory), entry("c", .directory), entry("d", .directory)),
        "/x/a": listing(entry("1")), "/x/b": listing(entry("2")),
        "/x/c": listing(entry("3")),
        "/x/d": listing(entry("f"), entry("g")),
    ]
    let reads = ReadLog()
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 6, nameBytes: 1_000))
    let progress = Mutex<ScanProgress?>(nil)
    let summary = await scan(listings, into: store, reads: reads) { report in
        progress.withLock { $0 = report }
    }

    #expect(reads.all == ["/x", "/x/d", "/x/c"])
    #expect(summary.partlyRead == 3 && summary.unreadable == 0 && !summary.wasCancelled)
    #expect(summary.files == 1)   // only what the tree holds
    // "d" keeps its two files' bytes; "a" and "b" were never read.
    #expect(summary.totalSize == 300)
    #expect(progress.withLock { $0 }?.bytesSeen == 300)
    let d = try #require(await store.node(atPath: "/x/d"))
    #expect(await store.row(d)?.size == 200)
    #expect(await store.node(atPath: "/x/c/3") != nil)
    for name in ["a", "b", "d"] {
        #expect(try await flags(store, "/x/\(name)").contains(.partlyRead), "\(name)")
    }
    #expect(try await !flags(store, "/x/c").contains(.partlyRead))
    #expect(await store.unverifiedPaths() == ["/x/a", "/x/b", "/x/d"])
}

@Test func treeIsFullWhenNoEntryFits() {
    let tree = FileTree(rootName: "r", rootPath: "/r", limits: FileTree.Limits(nodes: 3, nameBytes: 4))
    #expect(!tree.isFull)
    tree.addChild(of: FileTree.root, name: "ab", kind: .file, allocatedSize: 1)
    #expect(!tree.isFull)   // one node and one byte left
    tree.addChild(of: FileTree.root, name: "c", kind: .file, allocatedSize: 1)
    #expect(tree.isFull)

    let nodes = FileTree(rootName: "r", rootPath: "/r", limits: FileTree.Limits(nodes: 2, nameBytes: 100))
    #expect(!nodes.isFull)
    nodes.addChild(of: FileTree.root, name: "a", kind: .file, allocatedSize: 1)
    #expect(nodes.isFull)
}

/// With the last millionth of the name budget left (1 KiB of the standard GiB, more than any one
/// name), the tree counts as full: a scan would otherwise read the rest of the disk for the few
/// folders small enough to fit there.
@Test func treeIsFullWithinAMillionthOfItsNameBudget() {
    #expect(FileTree.Limits.standard.leastNameRoom == 1_024)
    #expect(FileTree.Limits(nodes: 10, nameBytes: 40).leastNameRoom == 1)

    let limits = FileTree.Limits(nodes: 100, nameBytes: 4 << 20)   // full with less than 4 bytes left
    let tree = FileTree(rootName: "r", rootPath: "/r", limits: limits)
    tree.addChild(of: FileTree.root, name: String(repeating: "n", count: (4 << 20) - 5), kind: .file, allocatedSize: 1)
    #expect(tree.hasRoom(nodes: 1, nameBytes: 4) && !tree.isFull)
    tree.addChild(of: FileTree.root, name: "a", kind: .file, allocatedSize: 1)
    #expect(tree.hasRoom(nodes: 1, nameBytes: 3) && tree.isFull)
}

// MARK: - The snapshot

@Test func leftOutFoldersSurviveASnapshot() async throws {
    // "d" does not fit and keeps its bytes; "c" fills the tree; "a" and "b" are never read.
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory), entry("b", .directory), entry("c", .directory), entry("d", .directory)),
        "/x/a": listing(entry("1")), "/x/b": listing(entry("2")),
        "/x/c": listing(entry("3.zip")),
        "/x/d": listing(entry("f.mov"), entry("g.mov")),
    ]
    let now: UInt32 = 1_700_000_000
    let store = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: now, history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 6, nameBytes: 1_000))
    _ = await scan(listings, into: store)
    let saved = await store.savedScan(target: .folder(path: "/x"), startedAt: now, hadFullDiskAccess: true)

    let reloaded = ScanStore(saved: try SavedScan(decoding: saved.encoded()), home: "/x", now: now,
                             history: FakeChangeHistory(start: nil))
    #expect(await reloaded.factsByPath() == store.factsByPath())
    for name in ["a", "b", "d"] {
        #expect(try await flags(reloaded, "/x/\(name)").contains(.partlyRead), "\(name)")
    }
    #expect(try await !flags(reloaded, "/x/c").contains(.partlyRead))
    #expect(await reloaded.unverifiedPaths() == ["/x/a", "/x/b", "/x/d"])
    let d = try #require(await reloaded.node(atPath: "/x/d"))
    #expect(await reloaded.row(d)?.size == 200)
    #expect(await reloaded.rootSize() == 300)
    for path in ["/x", "/x/d", "/x/c"] {
        let was = try #require(await store.totals(at: path))
        let now = try #require(await reloaded.totals(at: path))
        #expect(was.categories == now.categories && was.ages == now.ages, "\(path)")
    }
    #expect(await reloaded.totals(at: "/x")?.ages == [.unknown: 200, .older: 100])
}
