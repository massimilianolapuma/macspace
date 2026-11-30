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
