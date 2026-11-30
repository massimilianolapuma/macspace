import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

/// `SavedScan`'s binary format (#33, Task 2).
private func saved(_ fx: Fixture) async throws -> SavedScan {
    let store = try await scannedStore(fx, partial: ["part"])
    return await store.savedScan(target: .folder(path: fx.root.path), startedAt: 1_700_000_000, hadFullDiskAccess: true)
}

@Test func codingRoundTrips() async throws {
    let fx = try richFixture(); defer { fx.cleanup() }
    var original = try await saved(fx)
    original.baseline = ChangeBaseline(eventID: 42, deviceUUIDs: [7: "UUID-7", -3: "UUID-minus"])
    let decoded = try SavedScan(decoding: original.encoded())
    #expect(decoded.target == original.target)
    #expect(decoded.rootPath == original.rootPath && decoded.rootInode == original.rootInode)
    #expect(decoded.rootDevice == original.rootDevice)
    #expect(decoded.startedAt == 1_700_000_000 && decoded.hadFullDiskAccess)
    #expect(decoded.baseline == original.baseline)
    let now = UInt32(time(nil))
    let a = ScanStore(saved: original, home: fx.root.path, now: now, history: FakeChangeHistory())
    let b = ScanStore(saved: decoded, home: fx.root.path, now: now, history: FakeChangeHistory())
    #expect(await a.factsByPath() == b.factsByPath())
    #expect(await a.unverifiedPaths() == b.unverifiedPaths())
    #expect(await a.hardLinkPaths() == b.hardLinkPaths())
    #expect(await a.installerCount() == b.installerCount())
    #expect(await a.device(ofDirectory: FileTree.root) == b.device(ofDirectory: FileTree.root))
    // The startup disk target, and no baseline, round trip too.
    original.target = .startupDisk
    original.baseline = nil
    let disk = try SavedScan(decoding: original.encoded())
    #expect(disk.target == .startupDisk && disk.baseline == nil)
}

@Test func decodingRejectsDamage() async throws {
    let fx = try richFixture(); defer { fx.cleanup() }
    let original = try await saved(fx)
    let data = original.encoded()
    func error(_ bytes: Data) -> SavedScanError? {
        do { _ = try SavedScan(decoding: bytes); return nil } catch { return error }
    }
    #expect(error(Data()) == .notASnapshot)
    var magic = data
    magic[0] ^= 0xFF
    #expect(error(magic) == .notASnapshot)
    // Version 1 recorded firmlinks with the system volume's placeholder IDs (#46): never reused.
    var version = data
    version.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(1).littleEndian) { Data($0) })
    #expect(error(version) == .unsupportedVersion(1))
    var future = data
    future.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(99).littleEndian) { Data($0) })
    #expect(error(future) == .unsupportedVersion(99))
    var flipped = data
    flipped[data.count / 2] ^= 0x01
    #expect(error(flipped) == .damaged)
    for cut in stride(from: 1, to: data.count, by: max(1, data.count / 10)) {
        let e = error(data.prefix(cut))
        #expect(e == .damaged || e == .notASnapshot, "cut at \(cut)")
    }
    // A consistent checksum over an inconsistent body: the structural checks catch it.
    var broken = original
    broken.tree.parents[1] = 5
    #expect(error(broken.encoded()) == .damaged)
    var cycle = original
    cycle.tree.nextSiblings[1] = 1
    #expect(error(cycle.encoded()) == .damaged)
    var badKind = original
    badKind.tree.kinds = ContiguousArray(badKind.tree.kinds.indices.map { _ in NodeKind.file })
    #expect(error(badKind.encoded()) == .damaged)  // the root (and every directory) must own a slot
    var names = original
    names.tree.nameEnds[names.tree.nameEnds.count - 1] += 1
    #expect(error(names.encoded()) == .damaged)
    var link = original
    link.hardLinks[0].links.append(NodeID(link.tree.count + 10))
    #expect(error(link.encoded()) == .damaged)
}

/// `saved` with node `id`'s name replaced by `bytes` (the name arena and its ends shifted to fit).
private func renamed(_ saved: SavedScan, node id: Int, to bytes: [UInt8]) -> SavedScan {
    var copy = saved
    let start = id == 0 ? 0 : Int(copy.tree.nameEnds[id - 1])
    let end = Int(copy.tree.nameEnds[id])
    copy.tree.nameBytes.replaceSubrange(start..<end, with: bytes)
    let shift = Int64(bytes.count) - Int64(end - start)
    for i in id..<copy.tree.nameEnds.count {
        copy.tree.nameEnds[i] = UInt32(Int64(copy.tree.nameEnds[i]) + shift)
    }
    return copy
}

/// A name a forged snapshot could use to reach outside its folder, or to stand for no entry at
/// all, makes the snapshot damaged (#61): the scan never records one.
@Test func decodingRejectsImpossibleNames() async throws {
    let fx = try richFixture(); defer { fx.cleanup() }
    let original = try await saved(fx)
    func error(_ saved: SavedScan) -> SavedScanError? {
        do { _ = try SavedScan(decoding: saved.encoded()); return nil } catch { return error }
    }
    #expect(error(renamed(original, node: 1, to: Array("plain name".utf8))) == nil)
    let last = original.tree.count - 1
    for id in [1, last] {
        for bad in ["", ".", "..", "a/b", "/", "../x", "a\u{0}b"] {
            #expect(error(renamed(original, node: id, to: Array(bad.utf8))) == .damaged, "node \(id): \(bad.debugDescription)")
        }
    }
    // The root's name is a display name, never part of a path (the root path is kept apart).
    #expect(error(renamed(original, node: 0, to: Array("Macintosh HD/x".utf8))) == nil)
}

/// Saving streams the format to the file, with no copy of it in memory: the file holds exactly
/// `encoded()`'s bytes, and decodes back.
@Test func writingStreamsTheSameBytes() async throws {
    let fx = try richFixture(); defer { fx.cleanup() }
    let place = try Fixture(); defer { place.cleanup() }
    var original = try await saved(fx)
    original.baseline = ChangeBaseline(eventID: 9, deviceUUIDs: [1: "U"])
    let file = place.root.appendingPathComponent("s.snapshot")
    try original.write(to: file)
    let bytes = try Data(contentsOf: file)
    #expect(bytes == original.encoded())
    #expect(try SavedScan(decoding: bytes).rootPath == original.rootPath)
}

// #65: macOS rejects a single `write` of more than INT_MAX bytes (EINVAL), and a big tree's arrays
// go to the file in one piece, so each write is clamped to `maxWrite`.

@Test func writeAllClampsEachWrite() throws {
    let bytes = [UInt8](0..<10)
    var asked: [Int] = []
    try bytes.withUnsafeBytes { buffer in
        try SavedScan.writeAll(buffer, maxWrite: 4) { _, count in
            asked.append(count)
            return count
        }
    }
    #expect(asked == [4, 4, 2])
}

@Test func writeAllFinishesShortWritesAndRetriesInterrupts() throws {
    let bytes = [UInt8](0..<10)
    var written: [UInt8] = []
    var interrupted = false
    try bytes.withUnsafeBytes { buffer in
        try SavedScan.writeAll(buffer, maxWrite: 1 << 30) { start, count in
            if !interrupted {
                interrupted = true
                errno = EINTR
                return -1
            }
            let n = min(count, 3)
            written += UnsafeRawBufferPointer(start: start, count: n)
            return n
        }
    }
    #expect(written == bytes)
}

@Test func writeAllThrowsTheWriteError() {
    let bytes = [UInt8](0..<10)
    #expect(throws: POSIXError(.EINVAL)) {
        try bytes.withUnsafeBytes { buffer in
            try SavedScan.writeAll(buffer, maxWrite: 4) { _, _ in
                errno = EINVAL
                return -1
            }
        }
    }
}

/// The real writer, clamped to a few bytes per write: the file still holds exactly `encoded()`.
@Test func snapshotWrittenInSmallWritesIsTheSameBytes() async throws {
    let fx = try richFixture(); defer { fx.cleanup() }
    let place = try Fixture(); defer { place.cleanup() }
    let original = try await saved(fx)
    let file = place.root.appendingPathComponent("small-writes.snapshot")
    let fd = open(file.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
    try #require(fd >= 0)
    defer { close(fd) }
    try original.write(toDescriptor: fd, maxWrite: 7)
    #expect(try Data(contentsOf: file) == original.encoded())
}
