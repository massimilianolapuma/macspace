import Darwin
import Foundation
import Synchronization
import Testing
@testable import MacSpaceCore

// #85, after review: what the app does with a folder read in part. Its bytes are a floor and its
// files are not in the tree, so nothing acts on it: no local copy removed, never a suggestion, and
// the Trash and a refresh know it by its flag alone. Plus the scan paths the first tests left
// unpinned: a read in flight when the tree fills, a cancelled scan, a refresh.

private struct AllUploaded: CloudStatus {
    func isUploaded(_ path: String) -> Bool? { true }
}

private func entry(_ name: String, _ kind: NodeKind = .file, bytes: UInt64 = 100, inode: UInt64) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: kind, allocatedSize: kind == .directory ? 0 : bytes, device: 1, inode: inode,
                   linkCount: 1, isMountPoint: false, isDataless: false, modificationTime: 1_600_000_000)
}

private func listing(_ entries: DirectoryEntry...) -> DirectoryListing {
    DirectoryListing(entries: entries, isComplete: true)
}

private let boundary = ScanBoundary(allowedDevices: [1], excludedPaths: [])

/// The paths a scan read, in order.
private final class ReadLog: Sendable {
    private let paths = Mutex<[String]>([])
    func add(_ path: String) { paths.withLock { $0.append(path) } }
    var all: [String] { paths.withLock { $0 } }
}

/// Reads `listings` (by path), recording every path read in `log`.
private func disk(_ listings: [String: DirectoryListing], _ log: ReadLog) -> ListingReader {
    { request throws(DirectoryReadError) in
        log.add(request.path)
        guard let listing = listings[request.path] else { throw .notFound }
        return listing
    }
}

private func isMarked(_ store: ScanStore, _ path: String) async throws -> Bool {
    let id = try #require(await store.node(atPath: path), "\(path)")
    return try #require(await store.row(id)).flags.contains(.partlyRead)
}

// MARK: - Local copies

/// "Rimuovi solo la copia locale" is not offered on a folder read in part, nor on a folder holding
/// one, and refuses them when asked all the same: it would evict files the tree does not hold,
/// and could not take their bytes back.
@Test func localCopyOfAFolderReadInPartIsNeitherOfferedNorRemoved() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("Documents/outer/folder/a.bin", bytes: 50_000)
    try fx.file("Documents/outer/folder/b.bin", bytes: 30_000)
    try fx.file("Documents/keep.bin", bytes: 20_000)
    // Root + Documents + outer + keep.bin + folder = 5 nodes of 6: the folder's two files do not fit.
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, history: FakeChangeHistory(),
                          limits: FileTree.Limits(nodes: 6, nameBytes: 10_000))
    let summary = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path), maxConcurrency: 1)
        .scan(into: store)
    let environment = SafetyEnvironment(
        home: fx.root.path, apps: .empty, runningBundleIDs: [], runningAppPaths: [],
        syncedHomeFolders: [fx.root.path + "/Documents"], now: UInt32(time(nil)),
        isWritable: { _ in true }, isUbiquitous: { _ in true })
    await store.setEnvironment(environment)
    let outer = try #require(await store.node(atPath: fx.root.path + "/Documents/outer"))
    let folder = try #require(await store.node(atPath: fx.root.path + "/Documents/outer/folder"))
    let keep = try #require(await store.node(atPath: fx.root.path + "/Documents/keep.bin"))
    let credited = try #require(await store.row(folder))
    try #require(summary.partlyRead == 1 && credited.flags.contains(.partlyRead) && credited.size > 0)
    let rootSize = await store.rootSize()

    let actions = RecordingDiskActions(trash: "/nonexistent")
    for item in [folder, outer] {
        #expect(await store.localCopies([item]).isEmpty)
        #expect(await !store.hasLocalCopy(item))
        #expect(await !store.resolveSelection([item]).hasLocalCopies)
        let outcome = await store.evictLocalCopies([item], actions: actions, cloud: AllUploaded(),
                                                   openFiles: { OpenFileSet(paths: []) })
        #expect(outcome.evicted.isEmpty)
        #expect(outcome.skipped.map(\.node) == [item])
        #expect(outcome.skipped.map(\.reason) == [.unverified])
    }
    #expect(actions.evicted.isEmpty)
    #expect(await store.rootSize() == rootSize)
    let onDisk = try DirectoryReader.read(path: fx.root.path + "/Documents/outer/folder").entries.map(\.allocatedSize)
    #expect(onDisk.count == 2 && onDisk.allSatisfy { $0 > 0 })

    // The snapshot the next launch opens offers no more: the mark is found again in the tree.
    let saved = await store.savedScan(target: .folder(path: fx.root.path), startedAt: UInt32(time(nil)),
                                      hadFullDiskAccess: true)
    let restored = ScanStore(saved: try SavedScan(decoding: saved.encoded()), home: fx.root.path,
                             history: FakeChangeHistory())
    await restored.setEnvironment(environment)
    for item in [folder, outer] {
        #expect(await restored.localCopies([item]).isEmpty)
        #expect(await !restored.hasLocalCopy(item))
    }
    #expect(await restored.hasLocalCopy(keep))

    // A file beside it, read whole, is offered and removed as before.
    #expect(await store.localCopies([keep]).map(\.node) == [keep])
    #expect(await store.hasLocalCopy(keep))
    let outcome = await store.evictLocalCopies([keep], actions: actions, cloud: AllUploaded(),
                                               openFiles: { OpenFileSet(paths: []) })
    #expect(outcome.evicted.map(\.node) == [keep] && outcome.skipped.isEmpty)
    #expect(actions.evicted == [fx.root.path + "/Documents/keep.bin"])
}

// MARK: - The flag alone

/// The Trash refuses a folder marked `.partlyRead`, and a folder holding one, by the flag alone:
/// a tree whose `unverifiedDirectories` misses it (the two are saved apart) is no way around.
@Test func trashRefusesAFolderMarkedPartlyReadOffTheUnverifiedList() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("marked/sub/f", bytes: 10_000)
    try fx.file("whole/sub/f", bytes: 10_000)
    let store = ScanStore(rootName: "fx", rootPath: fx.root.path, home: fx.root.path, history: FakeChangeHistory(start: nil))
    _ = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path)).scan(into: store)
    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    await store.insertTreeFlags(.partlyRead, at: fx.root.path + "/marked/sub")
    try #require(await store.unverifiedDirectories.isEmpty)

    let actions = RecordingDiskActions(trash: bin.root.path)
    for path in ["/marked/sub", "/marked"] {   // one at a time: a folder below another selected one goes with it
        let id = try #require(await store.node(atPath: fx.root.path + path))
        let outcome = await store.trash([id], actions: actions, packages: FakePackageProbe(packages: []),
                                        openFiles: { OpenFileSet(paths: []) }, expectedVerdicts: nil)
        #expect(outcome.skipped.map(\.node) == [id], "\(path)")
        #expect(outcome.skipped.map(\.reason) == [.containsUnverified], "\(path)")
    }
    #expect(actions.moved.isEmpty)

    // The folder beside it, read whole, goes.
    let whole = try #require(await store.node(atPath: fx.root.path + "/whole"))
    let outcome = await store.trash([whole], actions: actions, packages: FakePackageProbe(packages: []),
                                    openFiles: { OpenFileSet(paths: []) }, expectedVerdicts: nil)
    #expect(outcome.skipped.isEmpty)
    #expect(actions.moved == [fx.root.path + "/whole"])
}

/// A refresh never takes from a snapshot the listing of a folder marked `.partlyRead`: it reads
/// it from disk, also when the snapshot's `unverifiedDirectories` misses it.
@Test func refreshReadsAFolderMarkedPartlyReadFromDiskOffTheUnverifiedList() async throws {
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory, inode: 10), entry("b", .directory, inode: 11)),
        "/x/a": listing(entry("f", inode: 20)),
        "/x/b": listing(entry("g", inode: 21)),
    ]
    let now: UInt32 = 1_700_000_000
    let first = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: now, history: FakeChangeHistory(start: nil))
    _ = await Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 1, listing: disk(listings, ReadLog()))
        .scan(into: first)
    var saved = await first.savedScan(target: .folder(path: "/x"), startedAt: now, hadFullDiskAccess: true)
    try #require(saved.unverifiedDirectories.isEmpty)
    // By hand: the flag, without the list entry.
    let a = try #require(await first.node(atPath: "/x/a"))
    saved.tree.flags[Int(a)].insert(.partlyRead)
    saved = try SavedScan(decoding: saved.encoded())

    let log = ReadLog()
    let store = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: now, history: FakeChangeHistory(start: nil))
    let summary = await Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 1,
                                listing: saved.listingReader(changed: [], disk: disk(listings, log))).scan(into: store)
    // The root has no known inode here, so it is read from disk too; "b" comes from the snapshot.
    #expect(log.all == ["/x", "/x/a"])
    #expect(summary.partlyRead == 0 && summary.totalSize == 200)
    #expect(try await !isMarked(store, "/x/a"))
}

// MARK: - Suggestions

@Test func aFolderReadInPartIsNotSuggested() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let long = String(repeating: "n", count: 200)
    try fx.file("Library/Caches/com.gone.x/\(long)", bytes: 2_000_000)
    try fx.file("Library/Caches/com.gone.y/b", bytes: 2_000_000)
    // "home" + "Library" + "Caches" + "com.gone.x" + "com.gone.y" + "b" = 38 bytes of 100: the
    // 200-byte name does not fit, whatever the order of the reads.
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path,
                          history: FakeChangeHistory(start: nil), limits: FileTree.Limits(nodes: 1_000, nameBytes: 100))
    _ = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path)).scan(into: store)
    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    let leftOut = try #require(await store.node(atPath: fx.root.path + "/Library/Caches/com.gone.x"))
    let row = try #require(await store.row(leftOut))
    // Big enough to be suggested, and judged as its neighbour is: only the mark keeps it out.
    try #require(row.flags.contains(.partlyRead) && row.size >= SafetyRules.suggestionMinSize)
    let neighbour = try #require(await store.node(atPath: fx.root.path + "/Library/Caches/com.gone.y"))
    #expect(await store.verdict(leftOut)?.reason == store.verdict(neighbour)?.reason)

    let names = await store.suggestions().flatMap(\.items).map(\.name)
    #expect(names == ["com.gone.y"])
}

// MARK: - The scan

/// A read already in flight when the tree fills ends on its own, and the folders it then queues
/// are not read: they count, and are marked, as read in part.
@Test func foldersQueuedByAReadInFlightWhenTheTreeFillsAreNotRead() async throws {
    // The tree counts as full with less than 4 bytes of names left. "x" + "a" + "b" + the long name
    // leave 3: full, yet "b"'s two one-byte subfolders still fit.
    let limits = FileTree.Limits(nodes: 100, nameBytes: 4 << 20)
    try #require(limits.leastNameRoom == 4)
    let long = String(repeating: "n", count: limits.nameBytes - 6)
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory, inode: 10), entry("b", .directory, inode: 11)),
        "/x/a": listing(entry(long, inode: 20)),
        "/x/b": listing(entry("s", .directory, inode: 12), entry("t", .directory, inode: 13)),
        "/x/b/s": listing(entry("1", inode: 21)), "/x/b/t": listing(entry("2", inode: 22)),
    ]
    let log = ReadLog()
    let reader = disk(listings, log)
    /// Opened once "a" is in the tree; "b"'s read waits for it (at most 10 s, then the test fails).
    let filled = Mutex(false)
    let timedOut = Mutex(false)
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil), limits: limits)
    let scanner = Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 2,
                          listing: { request throws(DirectoryReadError) in
        if request.path == "/x/b" {
            var waited = 0
            while !filled.withLock({ $0 }) {
                guard waited < 10_000 else { timedOut.withLock { $0 = true }; break }
                usleep(1_000)
                waited += 1
            }
        }
        return try reader(request)
    })
    let scan = Task { await scanner.scan(into: store) }
    // Root, "a", "b" and the long-named file: "a" was read and added, with "b" still in flight.
    while await store.treeSize().nodes < 4, !timedOut.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
    filled.withLock { $0 = true }
    let summary = await scan.value

    #expect(!timedOut.withLock { $0 })
    #expect(log.all.sorted() == ["/x", "/x/a", "/x/b"])
    #expect(!summary.wasCancelled)
    #expect(summary.partlyRead == 2 && summary.unreadable == 0)
    #expect(summary.files == 1 && summary.directories == 4)
    #expect(try await isMarked(store, "/x/b/s"))
    #expect(try await isMarked(store, "/x/b/t"))
    #expect(try await !isMarked(store, "/x/b"))
    #expect(try await !isMarked(store, "/x/a"))
    #expect(await store.unverifiedPaths() == ["/x/b/s", "/x/b/t"])
}

/// A scan cancelled once its tree is full: the folders still queued would not have been read
/// anyway, so they count and are marked as read in part, as in a scan that ran to its end. The
/// folder whose read the cancellation caught is unverified, not marked.
@Test func cancelledScanWithAFullTreeStillCountsTheQueuedFolders() async throws {
    // Root + a, b, c, d = 5 nodes of 6: "d", read first, fills the tree, and cancels the scan from
    // inside its read.
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory, inode: 10), entry("b", .directory, inode: 11),
                      entry("c", .directory, inode: 12), entry("d", .directory, inode: 13)),
        "/x/d": listing(entry("f", inode: 20)),
    ]
    let log = ReadLog()
    let reader = disk(listings, log)
    let running = Mutex<Task<ScanSummary, Never>?>(nil)
    let started = Mutex(false)
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil),
                          limits: FileTree.Limits(nodes: 6, nameBytes: 1_000))
    let scanner = Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 1,
                          listing: { request throws(DirectoryReadError) in
        if request.path == "/x/d" {
            while !started.withLock({ $0 }) { usleep(1_000) }
            running.withLock { $0?.cancel() }
        }
        return try reader(request)
    })
    let task = Task { await scanner.scan(into: store) }
    running.withLock { $0 = task }
    started.withLock { $0 = true }
    let summary = await task.value

    #expect(summary.wasCancelled)
    #expect(log.all == ["/x", "/x/d"])
    #expect(summary.partlyRead == 3)
    for name in ["a", "b", "c"] {
        #expect(try await isMarked(store, "/x/\(name)"), "\(name)")
    }
    #expect(try await !isMarked(store, "/x/d"))
    #expect(await store.unverifiedPaths() == ["/x/a", "/x/b", "/x/c", "/x/d"])
}

// MARK: - The refresh

/// A refresh of a scan holding a folder left out for room reads that folder from disk again: read
/// whole, it loses the mark and its files are counted once; left out again, it keeps the mark and
/// its bytes, counted once.
@Test func refreshReadsALeftOutFolderAgainAndCountsItOnce() async throws {
    let listings: [String: DirectoryListing] = [
        "/x": listing(entry("a", .directory, inode: 10), entry("b", .directory, inode: 11)),
        "/x/a": listing(entry("f.mov", inode: 20), entry("g.mov", inode: 21)),
        "/x/b": listing(entry("h.zip", inode: 22)),
    ]
    let now: UInt32 = 1_700_000_000
    // Root + a + b = 3 nodes of 5; "b", read first, takes one; "a"'s two do not fit; not full.
    let tight = FileTree.Limits(nodes: 5, nameBytes: 1_000)
    let first = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: now, history: FakeChangeHistory(start: nil),
                          limits: tight)
    let scanned = await Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 1,
                                listing: disk(listings, ReadLog())).scan(into: first)
    try #require(scanned.partlyRead == 1 && scanned.totalSize == 300)
    let saved = try SavedScan(decoding: await first.savedScan(target: .folder(path: "/x"), startedAt: now,
                                                             hadFullDiskAccess: true).encoded())

    func refreshed(_ limits: FileTree.Limits) async -> (store: ScanStore, summary: ScanSummary, reads: [String]) {
        let log = ReadLog()
        let store = ScanStore(rootName: "x", rootPath: "/x", home: "/x", now: now,
                              history: FakeChangeHistory(start: nil), limits: limits)
        let summary = await Scanner(rootPath: "/x", boundary: boundary, maxConcurrency: 1,
                                    listing: saved.listingReader(changed: [], disk: disk(listings, log))).scan(into: store)
        return (store, summary, log.all)
    }

    // With room: read whole.
    let roomy = await refreshed(FileTree.Limits(nodes: 100, nameBytes: 1_000))
    #expect(roomy.reads == ["/x", "/x/a"])   // "b" comes from the snapshot
    #expect(roomy.summary.partlyRead == 0 && roomy.summary.totalSize == 300 && roomy.summary.files == 3)
    #expect(try await !isMarked(roomy.store, "/x/a"))
    #expect(await roomy.store.node(atPath: "/x/a/f.mov") != nil)
    #expect(await roomy.store.unverifiedPaths().isEmpty)
    #expect(await roomy.store.ageTotals(of: FileTree.root) == [.older: 300])

    // Without: left out again.
    let again = await refreshed(tight)
    #expect(again.reads == ["/x", "/x/a"])
    #expect(again.summary.partlyRead == 1 && again.summary.totalSize == 300 && again.summary.files == 1)
    #expect(try await isMarked(again.store, "/x/a"))
    let a = try #require(await again.store.node(atPath: "/x/a"))
    #expect(await again.store.row(a)?.size == 200)
    #expect(await again.store.childCount(of: a) == 0)
    #expect(await again.store.unverifiedPaths() == ["/x/a"])
    #expect(await again.store.ageTotals(of: FileTree.root) == [.older: 100, .unknown: 200])
}
