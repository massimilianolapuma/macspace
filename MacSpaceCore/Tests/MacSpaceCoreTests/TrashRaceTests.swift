import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

/// #58: a folder above an item swapped for a symbolic link while `trash` runs its slow checks
/// (step 8, the duplicates guard) must not redirect the move. The identity of the item and of
/// every folder above it is checked last, right before the move, without following links.
private let nothingOpen: @Sendable () -> OpenFileSet = { OpenFileSet(paths: []) }
private let noPackages = FakePackageProbe(packages: [])

private func scanned(_ fx: Fixture, rootPath: String? = nil) async throws -> ScanStore {
    let root = rootPath ?? fx.root.path
    let store = ScanStore(rootName: "home", rootPath: root, home: fx.root.path, now: UInt32(time(nil)))
    _ = await Scanner(rootPath: root, boundary: try .forFolder(root)).scan(into: store)
    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    return store
}

private func node(_ store: ScanStore, _ path: String) async throws -> NodeID {
    try #require(await store.node(atPath: path))
}

private func exists(_ path: String) -> Bool {
    var info = Darwin.stat()
    return lstat(path, &info) == 0
}

/// Moves the folder `rel` of `fx` to `aside` and puts a symbolic link to `target` in its place.
private func swap(_ fx: Fixture, _ rel: String, aside: String, for target: URL) throws {
    let path = fx.root.path + "/" + rel
    guard rename(path, fx.root.path + "/" + aside) == 0 else { throw POSIXError(.EIO) }
    try fx.symlink(rel, to: target)
}

@Test func ancestorSwappedAfterTheSlowChecksIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/sub/item/f", bytes: 10_000)
    try fx.file("Decoy/item/precious", bytes: 10_000)
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/sub/item")

    let actions = RecordingDiskActions(trash: bin.root.path)
    // Step 8 has walked the folder; then `Projects/sub` leads to `Decoy`, whose `item` was never
    // confirmed.
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current,
                                    afterSlowChecks: { _ in
                                        try? swap(fx, "Projects/sub", aside: "Projects/sub-old",
                                                  for: fx.root.appendingPathComponent("Decoy"))
                                    })
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(outcome.moved.isEmpty && actions.moved.isEmpty)
    #expect(exists(fx.root.path + "/Decoy/item/precious"))
    #expect(exists(fx.root.path + "/Projects/sub-old/item/f"))
    #expect(await store.row(item)?.flags.contains(.removed) == false)
}

@Test func ancestorSwappedForALinkToItselfIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/sub/item/f", bytes: 10_000)
    try fx.dir("Elsewhere")
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/sub/item")

    let actions = RecordingDiskActions(trash: bin.root.path)
    // The same folders, now reached through a link: every inode still matches, but the path the
    // rules judged (and the move resolves) is not the one the scan read.
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current,
                                    afterSlowChecks: { _ in
                                        try? swap(fx, "Projects/sub", aside: "Elsewhere/sub",
                                                  for: fx.root.appendingPathComponent("Elsewhere/sub"))
                                    })
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(actions.moved.isEmpty && exists(fx.root.path + "/Elsewhere/sub/item/f"))
}

@Test func itemSwappedAfterTheSlowChecksIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/item/f", bytes: 10_000)
    try fx.file("Decoy/precious", bytes: 10_000)
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/item")

    let actions = RecordingDiskActions(trash: bin.root.path)
    // The item itself becomes a link: the move would take the link, not what the user confirmed.
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current,
                                    afterSlowChecks: { _ in
                                        try? swap(fx, "Projects/item", aside: "Projects/item-old",
                                                  for: fx.root.appendingPathComponent("Decoy"))
                                    })
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(actions.moved.isEmpty)
}

@Test func slowChecksFindNothingAndTheItemMoves() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/sub/item/f", bytes: 10_000)
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/sub/item")

    let actions = RecordingDiskActions(trash: bin.root.path)
    var hooked: [NodeID] = []
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current,
                                    afterSlowChecks: { hooked.append($0) })
    #expect(hooked == [item])
    #expect(outcome.moved.map(\.node) == [item] && outcome.skipped.isEmpty)
    #expect(actions.moved == [fx.root.path + "/Projects/sub/item"])
}

/// The scan root spelled through a symbolic link above it (as `/tmp`, or `/var/folders` for every
/// fixture): links above the root are the system's, and the move resolves them the same way.
@Test func rootBelowASymlinkStillMoves() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let links = try Fixture(); defer { links.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/a/x.bin", bytes: 10_000)
    try links.symlink("via", to: fx.root)
    let root = links.root.path + "/via/Projects"
    let store = try await scanned(fx, rootPath: root)
    let a = try await node(store, root + "/a")

    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([a], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil)
    #expect(outcome.skipped.isEmpty)
    #expect(actions.moved == [root + "/a"])
    #expect(!exists(fx.root.path + "/Projects/a"))
}

/// #46: a store rooted at `/` reaches a fixture through `/private`, a firmlink of the startup disk,
/// recorded (as the scanner records it) with the inode of the folder it leads to. The walk from the
/// root must accept it, and still tell another object.
@Test func firmlinkedAncestorIsAccepted() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("Projects/a.bin", bytes: 10_000)
    let real = try #require(realpath(fx.root.path + "/Projects/a.bin", nil).map { pointer in
        defer { free(pointer) }
        return String(cString: pointer)
    })
    try #require(real.hasPrefix("/private/"))
    let realHome = String(real.dropLast("/Projects/a.bin".count))

    let store = ScanStore(rootName: "Macintosh HD", rootPath: "/", home: realHome, now: UInt32(time(nil)))
    let rootEntry = try DirectoryReader.stat(path: "/")
    await store.markScanStarted(rootInode: rootEntry.inode, rootDevice: rootEntry.device, baseline: nil)
    var devices: Set<Int32> = [rootEntry.device]
    var parent = FileTree.root
    var parentPath = "/"
    let names = real.dropFirst().split(separator: "/").map(String.init)
    for name in names {
        let entry = try #require(try DirectoryReader.read(path: parentPath).entries.first { $0.name == name })
        devices.insert(entry.device)
        let inserted = await store.insert([entry], under: parent, parentPath: parentPath,
                                          boundary: ScanBoundary(allowedDevices: devices, excludedPaths: []))
        if entry.kind == .directory {
            let child = try #require(inserted.descend.first)
            (parent, parentPath) = (child.id, child.path)
        }
    }
    let file = try await node(store, real)
    let projects = try await node(store, realHome + "/Projects")
    #expect(await store.path(of: file) == real)
    #expect(try DirectoryReader.read(path: "/").entries.first { $0.name == "private" }?.isFirmlink == true)

    // The rules protect `/private/var/folders` (step 3), so `trash` never gets this far: the disk
    // check (steps 7 and 9) is asked directly.
    #expect(await store.onDiskBlocker(file, devices: devices) == nil)
    // It does refuse a changed object on the same walk.
    #expect(rename(fx.root.path + "/Projects", fx.root.path + "/Projects-old") == 0)
    try fx.file("Projects/a.bin", bytes: 10_000)
    #expect(await store.onDiskBlocker(file, devices: devices) == .changed)
    #expect(await store.onDiskBlocker(projects, devices: devices) == .changed)
}

// MARK: - The disk check's mechanism (steps 7 and 9)

extension ScanStore {
    /// Overwrites the device the scan recorded for the folder `id`.
    func setRecordedDevice(_ device: Int32, forDirectory id: NodeID) { tree.setDevice(device, forDirectory: id) }
}

/// Trashes `Projects/sub/item` of a fresh scan of `fx`, running `meddle` after the slow checks.
private func trashItem(_ fx: Fixture, _ bin: Fixture, before: (ScanStore, NodeID) async -> Void = { _, _ in },
                       meddle: @Sendable (NodeID) -> Void) async throws -> (TrashOutcome, [String]) {
    try fx.file("Projects/sub/item/f", bytes: 10_000)
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/sub/item")
    await before(store, item)
    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current,
                                    afterSlowChecks: meddle)
    return (outcome, actions.moved)
}

@Test func ancestorRemovedAfterTheSlowChecksIsMissing() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let (outcome, moved) = try await trashItem(fx, bin) { _ in
        try? FileManager.default.removeItem(atPath: fx.root.path + "/Projects/sub")
    }
    #expect(outcome.skipped.map(\.reason) == [.missing])
    #expect(moved.isEmpty)
}

@Test func ancestorUnreadableAfterTheSlowChecksFails() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let sub = fx.root.path + "/Projects/sub"
    defer { chmod(sub, 0o755) }
    let (outcome, moved) = try await trashItem(fx, bin) { _ in chmod(sub, 0) }
    #expect(outcome.skipped.map(\.reason) == [.failed(NSError(domain: NSPOSIXErrorDomain,
                                                                  code: Int(EACCES)).localizedDescription)])
    #expect(moved.isEmpty)
}

@Test func ancestorReplacedByAnotherFolderAfterTheSlowChecksIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let (outcome, moved) = try await trashItem(fx, bin) { _ in
        rename(fx.root.path + "/Projects/sub", fx.root.path + "/Projects/sub-old")
        _ = try? fx.file("Projects/sub/item/f", bytes: 10_000)
    }
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(moved.isEmpty && exists(fx.root.path + "/Projects/sub/item/f"))
}

@Test func ancestorReplacedByAFileAfterTheSlowChecksIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let (outcome, moved) = try await trashItem(fx, bin) { _ in
        rename(fx.root.path + "/Projects/sub", fx.root.path + "/Projects/sub-old")
        _ = try? fx.file("Projects/sub", bytes: 10)
    }
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(moved.isEmpty)
}

/// A folder above the item on another device than the scan recorded: a path-based check that
/// compares only inodes lets it through.
@Test func ancestorOnAnotherDeviceIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let (outcome, moved) = try await trashItem(fx, bin, before: { store, _ in
        let projects = await store.node(atPath: fx.root.path + "/Projects")
        let real = try? DirectoryReader.stat(path: fx.root.path + "/Projects")
        if let projects, let real { await store.setRecordedDevice(real.device &+ 1, forDirectory: projects) }
    }, meddle: { _ in })
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(moved.isEmpty)
}

// MARK: - After the move (step 11)

/// `DiskActions` that runs `before` right before a real move into `bin` (as a swap landing inside
/// `FileManager.trashItem`), and reports what `after` makes of the result.
private final class MeddlingDiskActions: DiskActions {
    let inner: RecordingDiskActions
    let before: @Sendable (String) -> Void
    let after: @Sendable (String, String?) -> String?

    init(bin: Fixture, before: @escaping @Sendable (String) -> Void = { _ in },
         after: @escaping @Sendable (String, String?) -> String? = { $1 }) {
        inner = RecordingDiskActions(trash: bin.root.path)
        self.before = before
        self.after = after
    }

    func moveToTrash(_ path: String) throws -> String? {
        before(path)
        return after(path, try inner.moveToTrash(path))
    }

    func evictLocalCopy(_ path: String) throws { try inner.evictLocalCopy(path) }
}

/// Trashes `Projects/sub/item` of a fresh scan of `fx` with `actions`; the outcome, and whether
/// the tree is as before.
private func trashWithin(_ fx: Fixture, _ actions: MeddlingDiskActions) async throws
    -> (outcome: TrashOutcome, item: NodeID, treeUntouched: Bool) {
    try fx.file("Projects/sub/item/f", bytes: 10_000)
    let store = try await scanned(fx)
    let item = try await node(store, fx.root.path + "/Projects/sub/item")
    let size = await store.rootSize()
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil)
    let removed = await store.row(item)?.flags.contains(.removed)
    let untouched = await store.rootSize() == size && removed == false
    return (outcome, item, untouched)
}

@Test func swapInsideTheMoveIsReported() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Decoy/item/precious", bytes: 10_000)
    let actions = MeddlingDiskActions(bin: bin, before: { _ in
        try? swap(fx, "Projects/sub", aside: "Projects/sub-old", for: fx.root.appendingPathComponent("Decoy"))
    })
    let (outcome, item, untouched) = try await trashWithin(fx, actions)
    // The decoy went: the user is told where it is, and the tree still holds the item.
    #expect(outcome.skipped == [TrashOutcome.Skipped(node: item, name: "item",
                                                     reason: .moveNotVerified(trashedPath: bin.root.path + "/item"))])
    #expect(outcome.moved.isEmpty && untouched)
    #expect(exists(bin.root.path + "/item/precious") && exists(fx.root.path + "/Projects/sub-old/item/f"))
}

@Test func itemStillInItsFolderAfterTheMoveIsReported() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let actions = MeddlingDiskActions(bin: bin, after: { path, trashed in
        mkdir(path, 0o755)
        return trashed
    })
    let (outcome, _, untouched) = try await trashWithin(fx, actions)
    #expect(outcome.skipped.map(\.reason) == [.moveNotVerified(trashedPath: bin.root.path + "/item")])
    #expect(outcome.moved.isEmpty && untouched)
}

@Test func anotherObjectInTheTrashIsReported() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let other = try bin.file("other", bytes: 10).path
    let actions = MeddlingDiskActions(bin: bin, after: { _, _ in other })
    let (outcome, _, untouched) = try await trashWithin(fx, actions)
    #expect(outcome.skipped.map(\.reason) == [.moveNotVerified(trashedPath: other)])
    #expect(outcome.moved.isEmpty && untouched)
}

@Test func moveWithoutAPathIsReported() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let actions = MeddlingDiskActions(bin: bin, after: { _, _ in nil })
    let (outcome, _, untouched) = try await trashWithin(fx, actions)
    // Nothing to compare the item with: not claimed as moved.
    #expect(outcome.skipped.map(\.reason) == [.moveNotVerified(trashedPath: nil)])
    #expect(outcome.moved.isEmpty && untouched)
}

@Test func verifiedMoveIsMoved() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let (outcome, item, untouched) = try await trashWithin(fx, MeddlingDiskActions(bin: bin))
    #expect(outcome.moved.map(\.node) == [item] && outcome.skipped.isEmpty && !untouched)
}

// MARK: - Names byte for byte

/// A store over `fx` holding, by hand, the chain `stored` (names as the tree holds them), each
/// node with the identity of the object at the matching component of `real` on disk (as a forged
/// snapshot could, #61). Returns the store and the last node.
private func handBuilt(_ fx: Fixture, stored: [String], real: [String]) async throws -> (ScanStore, NodeID) {
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, now: UInt32(time(nil)))
    let device = try DirectoryReader.stat(path: fx.root.path).device
    let boundary = ScanBoundary(allowedDevices: [device], excludedPaths: [])
    var parent = FileTree.root
    var parentPath = fx.root.path
    var realPath = fx.root.path
    var last = FileTree.root
    for (name, realName) in zip(stored, real) {
        realPath += "/" + realName
        let on = try DirectoryReader.stat(path: realPath)
        let entry = DirectoryEntry(name: name, kind: on.kind, allocatedSize: on.allocatedSize, device: on.device,
                                   inode: on.inode, linkCount: on.linkCount, isMountPoint: false, isDataless: false)
        let inserted = await store.insert([entry], under: parent, parentPath: parentPath, boundary: boundary)
        last = try #require(await store.node(atPath: parentPath + "/" + name))
        if on.kind == .directory, let child = inserted.descend.first {
            _ = await store.insert([], under: child.id, parentPath: child.path, boundary: boundary)
            (parent, parentPath) = (child.id, child.path)
        }
    }
    await store.markScanFinished(allowedDevices: [device])
    await store.setEnvironment(.system(home: fx.root.path, apps: .empty))
    return (store, last)
}

/// `~/Library/Keychains` held as `~/Library/\u{212A}eychains` (KELVIN SIGN): the rules do not
/// know the name, but APFS opens the real folder through it.
@Test func kelvinLookAlikeItemIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Library/Keychains/login.keychain-db", bytes: 10_000)
    let (store, item) = try await handBuilt(fx, stored: ["Library", "\u{212A}eychains"],
                                            real: ["Library", "Keychains"])
    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil)
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(actions.moved.isEmpty && exists(fx.root.path + "/Library/Keychains/login.keychain-db"))
}

/// A file inside `X.photoslibrary`, held as inside `X.photo\u{17F}library` (LATIN SMALL LETTER LONG
/// S): an ancestor's name differs from the disk's.
@Test func longSLookAlikeAncestorIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Pictures/X.photoslibrary/database/x.db", bytes: 10_000)
    let (store, item) = try await handBuilt(fx, stored: ["Pictures", "X.photo\u{17F}library", "database", "x.db"],
                                            real: ["Pictures", "X.photoslibrary", "database", "x.db"])
    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil)
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(actions.moved.isEmpty && exists(fx.root.path + "/Pictures/X.photoslibrary/database/x.db"))
}

/// Only case differs (`projects` for `Projects`): APFS opens it all the same; the tree's name is not
/// the disk's.
@Test func caseLookAlikeAncestorIsChanged() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/a.bin", bytes: 10_000)
    let (store, item) = try await handBuilt(fx, stored: ["projects", "a.bin"], real: ["Projects", "a.bin"])
    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([item], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                    expectedVerdicts: nil)
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(actions.moved.isEmpty)
}

/// Names as the disk spells them still move: plain, accented (NFC, as APFS keeps it), and both
/// links of a hard-linked file.
@Test func exactNamesStillMove() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try fx.file("Projects/plain/x.bin", bytes: 10_000)
    try fx.file("Projects/caf\u{E9}/r\u{E9}sum\u{E9}.txt", bytes: 10_000)
    let linked = try fx.file("Projects/links/a.bin", bytes: 10_000)
    try fx.hardLink("Projects/links/b.bin", to: linked)
    let store = try await scanned(fx)
    let ids = [
        try await node(store, fx.root.path + "/Projects/plain"),
        try await node(store, fx.root.path + "/Projects/caf\u{E9}/r\u{E9}sum\u{E9}.txt"),
        try await node(store, fx.root.path + "/Projects/links/b.bin"),
        try await node(store, fx.root.path + "/Projects/links/a.bin"),
    ]
    let actions = RecordingDiskActions(trash: bin.root.path)
    for id in ids {
        let outcome = await store.trash([id], actions: actions, packages: noPackages, openFiles: nothingOpen,
                                        expectedVerdicts: nil)
        #expect(outcome.skipped.isEmpty, "\(outcome.skipped)")
        #expect(outcome.moved.map(\.node) == [id])
    }
    #expect(actions.moved.count == 4)
}
