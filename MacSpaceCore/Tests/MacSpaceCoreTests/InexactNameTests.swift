import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

/// Names that are not valid UTF-8 (#66): only NFS, SMB or FUSE volumes can hold them, so these
/// tests hand the scanner such entries directly (APFS refuses to create them).

private func entry(_ name: String, _ kind: NodeKind, size: UInt64 = 0, device: Int32 = 1, inode: UInt64,
                   exact: Bool = true) -> DirectoryEntry {
    DirectoryEntry(name: name, kind: kind, allocatedSize: size, device: device, inode: inode, linkCount: 1,
                   isMountPoint: false, isDataless: false, nameIsExact: exact)
}

@Test func insertNeverDescendsAFolderWhoseNameIsNotExact() async throws {
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil))
    let inserted = await store.insert(
        [entry("d\u{FFFD}", .directory, inode: 7, exact: false), entry("f\u{FFFD}", .file, size: 4096, inode: 8, exact: false),
         entry("ok", .directory, inode: 9)],
        under: FileTree.root, parentPath: "/x", boundary: ScanBoundary(allowedDevices: [1], excludedPaths: []))
    // Only the folder named exactly is read; the other is marked as a folder the scan could not read.
    #expect(inserted.descend.map(\.path) == ["/x/ok"])
    #expect(inserted.unreadable == 1)
    #expect(inserted.bytes == 4096)
    let rows = await store.rows(childrenOf: FileTree.root, limit: 10)
    let folder = try #require(rows.first { $0.name == "d\u{FFFD}" })
    let file = try #require(rows.first { $0.name == "f\u{FFFD}" })
    #expect(folder.flags.contains(.unreadable))
    // A file keeps its size: it is counted, only never reached through its name.
    #expect(file.size == 4096 && !file.flags.contains(.unreadable))
    #expect(rows.first { $0.name == "ok" }?.flags.contains(.unreadable) == false)
}

/// The issue's case: a folder whose name is not valid UTF-8 sits next to a sibling literally named
/// with U+FFFD. The scanner must not list the sibling's contents under it (counting them twice):
/// it is unreadable, so its parent holds unverified content for the Trash, and the file whose name
/// is not exact is refused by path.
@Test func folderWithAnInexactNameIsUnreadableNotItsSibling() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("p/x\u{FFFD}/big.bin", bytes: 200_000)
    try fx.file("p/keep.txt", bytes: 4096)
    let parent = fx.root.path + "/p"
    let sibling = try DirectoryReader.stat(path: parent + "/x\u{FFFD}")
    let reference = try await scannedStore(fx)

    // The parent's listing also names the invalid "x\xFF" folder and a "y\xFF.bin" file; everything
    // else reads by path alone, so only the reader's flag can stop the scan from reaching the sibling.
    let scanner = Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path), maxConcurrency: 1,
                          listing: { request throws(DirectoryReadError) in
        var listing = try DirectoryReader.read(path: request.path)
        if request.path == parent {
            listing.entries += [
                entry("x\u{FFFD}", .directory, device: sibling.device, inode: sibling.inode &+ 1_000_000, exact: false),
                entry("y\u{FFFD}.bin", .file, size: 8192, device: sibling.device, inode: sibling.inode &+ 1_000_001,
                      exact: false),
            ]
        }
        return listing
    })
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, now: UInt32(time(nil)),
                          history: FakeChangeHistory())
    let summary = await scanner.scan(into: store)
    #expect(summary.unreadable == 1)
    #expect(await store.rootSize() == reference.rootSize() + 8192)

    let p = try #require(await store.node(atPath: parent))
    let rows = await store.rows(childrenOf: p, limit: 10)
    let named = rows.filter { $0.name == "x\u{FFFD}" }
    try #require(named.count == 2)
    let inexact = try #require(named.first { $0.flags.contains(.unreadable) })
    #expect(!inexact.hasChildren && inexact.size == 0)
    #expect(named.filter { $0.flags.contains(.unreadable) }.count == 1)
    let file = try #require(rows.first { $0.name == "y\u{FFFD}.bin" })
    #expect(file.size == 8192)

    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    let actions = RecordingDiskActions(trash: bin.root.path)
    let packages = FakePackageProbe(packages: [])
    let outcome = await store.trash([p], actions: actions, packages: packages,
                                    openFiles: { OpenFileSet(paths: []) }, expectedVerdicts: nil)
    #expect(outcome.skipped.map(\.reason) == [.containsUnverified])
    let alone = await store.trash([file.id], actions: actions, packages: packages,
                                  openFiles: { OpenFileSet(paths: []) }, expectedVerdicts: nil)
    #expect(alone.skipped.map(\.reason) == [.refused])
    #expect(actions.moved.isEmpty)
}

@Test func newFolderWithAnInexactNameIsUnverifiedAtTrashTime() async {
    // Step 8 of `trash` judges content added since the scan; a new folder whose name is not exact
    // cannot be walked through its name, so its contents are unknown.
    let store = ScanStore(rootName: "x", rootPath: "/x", history: FakeChangeHistory(start: nil))
    let inexact = entry("n\u{FFFD}", .directory, inode: 7, exact: false)
    #expect(await store.judged(inexact, path: "/x/n\u{FFFD}", category: .other, flags: [], devices: [1])
        == .containsUnverified)
    let exact = entry("n\u{FFFD}", .directory, inode: 7)
    #expect(await store.judged(exact, path: "/x/n\u{FFFD}", category: .other, flags: [], devices: [1]) == nil)
}

@Test func refreshReadsFromDiskOnlyTheFolderItExpects() async throws {
    // A refresh reads a changed folder from disk with the identity its saved parent gave: a folder
    // put in its place since is another one, so it is not listed as the saved folder.
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/f", bytes: 1)
    let path = fx.root.path + "/a"
    let old = try DirectoryReader.stat(path: path)
    let saved = try await scannedStore(fx).savedScan(target: .folder(path: fx.root.path), startedAt: UInt32(time(nil)),
                                                    hadFullDiskAccess: true)
    try FileManager.default.moveItem(atPath: path, toPath: fx.root.path + "/moved")
    try fx.file("a/g", bytes: 1)
    let reader = saved.listingReader(changed: [path])
    #expect(throws: DirectoryReadError.replaced) {
        try reader(DirectoryRequest(path: path, device: old.device, inode: old.inode))
    }
}
