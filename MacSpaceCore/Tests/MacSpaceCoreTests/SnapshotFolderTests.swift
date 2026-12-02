import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

/// `SnapshotFolder`: the startup disk's and the last folder's snapshots (#33, Task 5).
private func saved(_ target: SavedScan.Target) async throws -> SavedScan {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/f", bytes: 10)
    let store = try await scannedStore(fx)
    return await store.savedScan(target: target, startedAt: 123, hadFullDiskAccess: true)
}

private func files(_ url: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
}

@Test func saveThenLoad() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let folder = SnapshotFolder(url: place.root.appendingPathComponent("Snapshots"))
    try folder.save(try await saved(.startupDisk))
    try folder.save(try await saved(.folder(path: "/tmp/one")))
    #expect(folder.load(.startupDisk)?.target == .startupDisk)
    #expect(folder.load(.folder(path: "/tmp/one"))?.startedAt == 123)
    #expect(files(place.root.appendingPathComponent("Snapshots")) == ["startup-disk.snapshot", "folder.snapshot"])
    // Another folder replaces the last one.
    try folder.save(try await saved(.folder(path: "/tmp/two")))
    #expect(folder.load(.folder(path: "/tmp/two")) != nil)
    #expect(folder.load(.startupDisk) != nil)
}

@Test func loadDeletesInvalidButNotForeign() async throws {   // Review Focus 2, #81
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    #expect(folder.load(.startupDisk) == nil)                       // missing
    try folder.save(try await saved(.folder(path: "/tmp/one")))
    #expect(folder.load(.folder(path: "/tmp/other")) == nil)        // another folder's: kept
    #expect(files(url).contains("folder.snapshot"))
    try Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: url.appendingPathComponent("startup-disk.snapshot"))
    #expect(folder.load(.startupDisk) == nil)                       // random bytes
    #expect(!files(url).contains("startup-disk.snapshot"))
    try folder.save(try await saved(.folder(path: place.root.path + "/missing")))
    folder.forgetGoneFolder()
    #expect(folder.load(.folder(path: place.root.path + "/missing")) == nil)
}

/// Picking another folder looks for its snapshot: the last folder's stays until the new folder's
/// scan ends and its own is saved in its place, so a cancelled scan of it loses nothing (#81).
@Test func anotherFoldersSnapshotSurvivesTheLoad() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let folder = SnapshotFolder(url: place.root.appendingPathComponent("Snapshots"))
    try folder.save(try await saved(.folder(path: "/tmp/one")))
    #expect(folder.load(.folder(path: "/tmp/two")) == nil)
    #expect(folder.load(.folder(path: "/tmp/one"))?.target == .folder(path: "/tmp/one"))
    try folder.save(try await saved(.folder(path: "/tmp/two")))
    #expect(folder.load(.folder(path: "/tmp/one")) == nil)
    #expect(folder.load(.folder(path: "/tmp/two")) != nil)
}

/// Opening another folder reads only the stored snapshot's header: a damaged payload after it is
/// neither hashed nor decoded then, and the file stays; loading its own folder finds the damage
/// and deletes it (#81).
@Test func anotherFoldersSnapshotIsJudgedByItsHeader() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.folder(path: "/tmp/one")))
    let file = url.appendingPathComponent("folder.snapshot")
    var bytes = try Data(contentsOf: file)
    bytes[bytes.count - 40] ^= 0xFF   // in the payload, past the header
    try bytes.write(to: file)
    #expect(folder.load(.folder(path: "/tmp/two")) == nil)
    #expect(try Data(contentsOf: file) == bytes)
    #expect(folder.load(.folder(path: "/tmp/one")) == nil)
    #expect(!files(url).contains("folder.snapshot"))
}

/// The folder snapshot goes only when the folder it was taken of is gone: never another folder's,
/// still there, because the remembered folder went (#81).
@Test func forgetGoneFolderKeepsAFolderStillThere() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    try place.dir("there")
    let there = place.root.appendingPathComponent("there").path
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.folder(path: there)))
    folder.forgetGoneFolder()
    #expect(folder.load(.folder(path: there)) != nil)
}

/// A folder snapshot of a folder deleted since goes at launch, whoever it was the last of: it
/// holds every file name of that folder (#81).
@Test func forgetGoneFolderDropsAFolderDeletedSince() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let gone = place.root.appendingPathComponent("gone").path
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.startupDisk))
    try folder.save(try await saved(.folder(path: gone)))
    folder.forgetGoneFolder()
    #expect(files(url) == ["startup-disk.snapshot"])
}

@Test func saveIsAtomic() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.startupDisk))
    try folder.save(try await saved(.startupDisk))
    #expect(files(url) == ["startup-disk.snapshot"])
}

@Test func standardFolderIsInTheAppsCaches() {
    #expect(SnapshotFolder.standard.url.path.hasSuffix("/Library/Caches/com.massilp.macspace/Snapshots"))
}

@Test func saveAndLoadDropLeftoverTemporaryFiles() async throws {   // review I3
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: url.appendingPathComponent(".ABC.tmp"))
    #expect(folder.load(.startupDisk) == nil)
    #expect(files(url).isEmpty)
    try Data([1, 2, 3]).write(to: url.appendingPathComponent(".DEF.tmp"))
    try folder.save(try await saved(.startupDisk))
    #expect(files(url) == ["startup-disk.snapshot"])
}

// MARK: - #63: never follow a link planted in place of the folder or its files

private func isLink(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
}

private func mode(_ url: URL) -> mode_t {
    var st = stat()
    _ = lstat(url.path, &st)
    return st.st_mode & 0o777
}

/// A folder that stands for a protected one: what it holds must survive every call.
private func victim(in place: Fixture) throws -> URL {
    let victim = place.root.appendingPathComponent("victim")
    try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
    try Data([1]).write(to: victim.appendingPathComponent(".keep.tmp"))
    try Data([2]).write(to: victim.appendingPathComponent("folder.snapshot"))
    try Data([3]).write(to: victim.appendingPathComponent("startup-disk.snapshot"))
    return victim
}

@Test func aSymlinkedFolderIsReplacedNotFollowed() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let victim = try victim(in: place)
    let url = place.root.appendingPathComponent("Snapshots")
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: victim)
    let folder = SnapshotFolder(url: url)
    #expect(folder.load(.startupDisk) == nil)
    folder.forgetGoneFolder()
    try folder.save(try await saved(.startupDisk))
    #expect(files(victim) == [".keep.tmp", "folder.snapshot", "startup-disk.snapshot"])
    #expect(try Data(contentsOf: victim.appendingPathComponent("startup-disk.snapshot")) == Data([3]))
    #expect(!isLink(url))
    #expect(folder.load(.startupDisk)?.target == .startupDisk)
}

@Test func aSymlinkedParentIsNotFollowed() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let victim = try victim(in: place)
    let app = place.root.appendingPathComponent("com.massilp.macspace")
    try FileManager.default.createSymbolicLink(at: app, withDestinationURL: victim)
    let folder = SnapshotFolder(base: place.root, components: ["com.massilp.macspace", "Snapshots"])
    #expect(folder.load(.startupDisk) == nil)
    try folder.save(try await saved(.startupDisk))
    #expect(files(victim) == [".keep.tmp", "folder.snapshot", "startup-disk.snapshot"])
    #expect(!isLink(app))
    #expect(folder.load(.startupDisk)?.target == .startupDisk)
}

@Test func aSymlinkedSnapshotIsNotRead() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let elsewhere = SnapshotFolder(url: place.root.appendingPathComponent("Elsewhere"))
    try elsewhere.save(try await saved(.startupDisk))
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.folder(path: "/tmp/one")))
    let target = place.root.appendingPathComponent("Elsewhere/startup-disk.snapshot")
    try FileManager.default.createSymbolicLink(at: url.appendingPathComponent("startup-disk.snapshot"), withDestinationURL: target)
    #expect(folder.load(.startupDisk) == nil)
    #expect(FileManager.default.fileExists(atPath: target.path))
}

@Test func leftoversAreRemovedOnlyAsFiles() throws {
    let place = try Fixture(); defer { place.cleanup() }
    let victim = try victim(in: place)
    let url = place.root.appendingPathComponent("Snapshots")
    try FileManager.default.createDirectory(at: url.appendingPathComponent(".dir.tmp"), withIntermediateDirectories: true)
    try Data([4]).write(to: url.appendingPathComponent(".dir.tmp/inner"))
    try FileManager.default.createSymbolicLink(at: url.appendingPathComponent(".link.tmp"), withDestinationURL: victim.appendingPathComponent(".keep.tmp"))
    try Data([5]).write(to: url.appendingPathComponent(".file.tmp"))
    #expect(SnapshotFolder(url: url).load(.startupDisk) == nil)
    #expect(files(url) == [".dir.tmp"])
    #expect(files(url.appendingPathComponent(".dir.tmp")) == ["inner"])
    #expect(FileManager.default.fileExists(atPath: victim.appendingPathComponent(".keep.tmp").path))
}

@Test func snapshotsArePrivateToTheUser() async throws {   // #59
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    let folder = SnapshotFolder(url: url)
    try folder.save(try await saved(.startupDisk))
    #expect(mode(url) == 0o700)
    #expect(mode(url.appendingPathComponent("startup-disk.snapshot")) == 0o600)
}

// MARK: - #82: a renamed volume takes its folder snapshot along

@Test func moveFolderRekeysTheSnapshot() async throws {
    let place = try Fixture(); defer { place.cleanup() }
    let folder = SnapshotFolder(url: place.root.appendingPathComponent("Snapshots"))
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/f", bytes: 10)
    let store = try await scannedStore(fx)
    let old = fx.root.path
    let saved = await store.savedScan(target: .folder(path: old), startedAt: 123, hadFullDiskAccess: true)
    try folder.save(saved)
    try folder.save(try await savedOf(.startupDisk))

    #expect(folder.moveFolder(from: old, to: "/Volumes/Foto", rootName: "Foto"))
    let moved = try #require(folder.load(.folder(path: "/Volumes/Foto")))
    // The same scan, under the new path and name.
    #expect(moved.rootPath == "/Volumes/Foto")
    #expect(moved.startedAt == 123 && moved.hadFullDiskAccess)
    #expect(moved.treeSize.nodes == saved.treeSize.nodes)
    let restored = ScanStore(saved: moved, history: FakeChangeHistory())
    #expect(await restored.row(FileTree.root)?.name == "Foto")
    let file = try #require(await restored.node(atPath: "/Volumes/Foto/a/f"))
    #expect(await restored.path(of: file) == "/Volumes/Foto/a/f")
    #expect(await restored.row(file)?.name == "f")
    // The startup disk's snapshot is not touched.
    #expect(folder.load(.startupDisk) != nil)
}

@Test func moveFolderWithoutThatSnapshotWritesNothing() throws {
    let place = try Fixture(); defer { place.cleanup() }
    let url = place.root.appendingPathComponent("Snapshots")
    let folder = SnapshotFolder(url: url)
    #expect(!folder.moveFolder(from: "/Volumes/USB", to: "/Volumes/Foto", rootName: "Foto"))
    #expect(files(url).isEmpty)
}

private func savedOf(_ target: SavedScan.Target) async throws -> SavedScan { try await saved(target) }
