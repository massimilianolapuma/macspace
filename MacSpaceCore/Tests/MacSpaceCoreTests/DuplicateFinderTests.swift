import Darwin
import Foundation
import Synchronization
import Testing
@testable import MacSpaceCore

/// `DuplicateFinder` and `DuplicateGroup` (#42), on real temporary files.

private func randomData(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    var bytes = [UInt8](repeating: 0, count: count)
    for i in stride(from: 0, to: count, by: 8) {
        let value = generator.next()
        withUnsafeBytes(of: value) { raw in
            for j in 0..<min(8, count - i) { bytes[i + j] = raw[j] }
        }
    }
    return Data(bytes)
}

/// Candidates for `rels` in `fx`, read from disk (node IDs are their index).
private func candidates(_ fx: Fixture, _ rels: [String], level: SafetyLevel = .normal,
                        inProject: Set<String> = []) throws -> [DuplicateCandidate] {
    try rels.enumerated().map { index, rel in
        let path = fx.root.path + "/" + rel
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.ENOENT) }
        return DuplicateCandidate(node: NodeID(index + 1), path: path, device: info.st_dev,
                                  inode: UInt64(info.st_ino), level: level, inProject: inProject.contains(rel))
    }
}

/// The system reader, counting full reads, with a hook run before each one.
private final class CountingReader: FileContentReader, @unchecked Sendable {
    let base = SystemFileContentReader()
    let fullReads = Mutex(0)
    let beforeFull: @Sendable (String) -> Void
    init(beforeFull: @escaping @Sendable (String) -> Void = { _ in }) { self.beforeFull = beforeFull }

    func attributes(_ path: String) -> FileAttributes? { base.attributes(path) }
    func hash(_ path: String, partial: Bool, expected: FileAttributes,
              progress: (UInt64) -> Void) throws(ReadFailure) -> [UInt8] {
        if !partial {
            fullReads.withLock { $0 += 1 }
            beforeFull(path)
        }
        return try base.hash(path, partial: partial, expected: expected, progress: progress)
    }
}

private func find(_ candidates: [DuplicateCandidate], _ fx: Fixture,
                  reader: any FileContentReader = SystemFileContentReader()) async -> DuplicateSearch {
    await DuplicateFinder.find(candidates, home: fx.root.path, reader: reader, progress: { _ in })
}

private func setTimes(_ path: String, access: Int, modification: Int) {
    var times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: modification, tv_usec: 0)]
    _ = utimes(path, &times)
}

private func suffix(_ copy: DuplicateCopy, _ fx: Fixture) -> String {
    String(copy.path.dropFirst(fx.root.path.count + 1))
}

// MARK: - Finder

@Test func finderGroupsIdenticalFiles() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(3_000_000)
    try fx.write("Documents/a.bin", data: data)
    try fx.write("Downloads/a.bin", data: data)
    try fx.write("Desktop/a copy.bin", data: data)
    try fx.write("Documents/other.bin", data: randomData(3_000_000))
    let rels = ["Downloads/a.bin", "Desktop/a copy.bin", "Documents/a.bin", "Documents/other.bin"]

    let search = await find(try candidates(fx, rels), fx)
    #expect(search.groups.count == 1)
    let group = try #require(search.groups.first)
    #expect(group.copies.count == 3)
    #expect(suffix(group.original, fx) == "Documents/a.bin")
    #expect(group.recoverable == 2 * 3_000_000)
    #expect(search.recoverable == 2 * 3_000_000)
    #expect(group.copies.dropFirst().allSatisfy(group.preselected))
    #expect(!group.preselected(group.original))
    #expect(search.unreadable == 0 && !search.wasCancelled)
}

@Test func finderSplitsOnPartialHashWithoutFullRead() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    var data = randomData(3_000_000)
    try fx.write("a.bin", data: data)
    data[0] ^= 0xFF
    try fx.write("b.bin", data: data)
    let reader = CountingReader()

    let search = await find(try candidates(fx, ["a.bin", "b.bin"]), fx, reader: reader)
    #expect(search.groups.isEmpty)
    #expect(reader.fullReads.withLock { $0 } == 0)
}

@Test func finderSplitsOnFullHash() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    var data = randomData(3_000_000)
    try fx.write("a.bin", data: data)
    data[1_500_000] ^= 0xFF
    try fx.write("b.bin", data: data)
    let reader = CountingReader()

    let search = await find(try candidates(fx, ["a.bin", "b.bin"]), fx, reader: reader)
    #expect(search.groups.isEmpty)
    #expect(reader.fullReads.withLock { $0 } == 2)
}

@Test func finderCountsUnreadable() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(2_000_000)
    try fx.write("a.bin", data: data)
    try fx.write("b.bin", data: data)
    let locked = try fx.write("c.bin", data: data)
    chmod(locked.path, 0o000)
    defer { chmod(locked.path, 0o644) }

    let search = await find(try candidates(fx, ["a.bin", "b.bin", "c.bin"]), fx)
    #expect(search.unreadable == 1)
    #expect(search.groups.count == 1)
    #expect(search.groups.first?.copies.count == 2)
}

@Test func finderDropsFileChangedWhileHashing() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(2_000_000)
    try fx.write("a.bin", data: data)
    try fx.write("b.bin", data: data)
    let changed = try fx.write("c.bin", data: data)
    let reader = CountingReader { path in
        guard path == changed.path, let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data([1]))
        try? handle.close()
    }

    let search = await find(try candidates(fx, ["a.bin", "b.bin", "c.bin"]), fx, reader: reader)
    let paths = search.groups.flatMap(\.copies).map(\.path)
    #expect(!paths.contains(changed.path))
    #expect(paths.count == 2)
}

@Test func finderCancelled() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    var rels: [String] = []
    for group in 0..<6 {
        let data = randomData(2_000_000)
        for copy in 0..<2 {
            try fx.write("g\(group)/c\(copy).bin", data: data)
            rels.append("g\(group)/c\(copy).bin")
        }
    }
    let list = try candidates(fx, rels)
    let task = Mutex<Task<DuplicateSearch, Never>?>(nil)
    let started = Task {
        await DuplicateFinder.find(list, home: fx.root.path, reader: SystemFileContentReader()) { progress in
            if progress.done > 0 { task.withLock { $0?.cancel() } }
        }
    }
    task.withLock { $0 = started }
    let search = await started.value
    #expect(search.wasCancelled)
    for group in search.groups {
        let contents = Set(group.copies.map { FileManager.default.contents(atPath: $0.path) })
        #expect(contents.count == 1)
    }
}

@Test func finderProgressReachesTotal() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(2_000_000)
    try fx.write("a.bin", data: data)
    try fx.write("b.bin", data: data)
    let last = Mutex<DuplicateProgress?>(nil)
    _ = await DuplicateFinder.find(try candidates(fx, ["a.bin", "b.bin"]), home: fx.root.path,
                                   reader: SystemFileContentReader()) { progress in
        last.withLock { $0 = progress }
    }
    let final = try #require(last.withLock { $0 })
    #expect(final.total > 0)
    #expect(final.done == final.total)
}

@Test func readerKeepsAccessTime() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let a = try fx.write("a.bin", data: randomData(2_000_000))
    let reader = SystemFileContentReader()
    // An access time older than the modification time: opening the file moves it. Other processes
    // on this Mac also read new files within seconds (measured: 20 of 20 in 4 s), so the times are
    // set right before each read and checked right after.
    let access = 1_717_200_000   // 2024-06-01
    let modification = 1_735_689_600   // 2025-01-01
    for partial in [true, false] {
        setTimes(a.path, access: access, modification: modification)
        let record = try #require(reader.attributes(a.path))
        _ = try reader.hash(a.path, partial: partial, expected: record) { _ in }
        var info = stat()
        #expect(stat(a.path, &info) == 0)
        #expect(info.st_atimespec.tv_sec == access, "partial: \(partial)")
        #expect(info.st_mtimespec.tv_sec == modification)
    }
}

// MARK: - Foreign copies (#62)

/// The system reader, reporting `foreign` paths as another user's files (a test cannot chown).
struct ForeignReader: FileContentReader {
    let base = SystemFileContentReader()
    let foreign: Set<String>

    func attributes(_ path: String) -> FileAttributes? {
        guard var record = base.attributes(path) else { return nil }
        if foreign.contains(path) { record.isForeign = true }
        return record
    }

    func hash(_ path: String, partial: Bool, expected: FileAttributes,
              progress: (UInt64) -> Void) throws(ReadFailure) -> [UInt8] {
        try base.hash(path, partial: partial, expected: expected, progress: progress)
    }
}

@Test func foreignOwnerRule() {
    let me: uid_t = 501
    func foreign(owner: uid_t = me, fileMode: mode_t = 0o644, parentOwner: uid_t = me,
                 parentMode: mode_t = 0o755) -> Bool {
        SystemFileContentReader.isForeign(owner: owner, fileMode: fileMode, parentOwner: parentOwner,
                                          parentMode: parentMode, user: me)
    }
    // The user's own file in their own folder only they can write: not foreign.
    #expect(!foreign())
    #expect(!foreign(parentMode: 0o700))
    // Owned by another user: foreign wherever it is.
    #expect(foreign(owner: 502))
    // In a folder another user owns: they can unlink it, or chmod the folder, at any time.
    #expect(foreign(parentOwner: 502))
    // Root can already remove anything: a root-owned file or folder is trusted.
    #expect(!foreign(owner: 0))
    #expect(!foreign(parentOwner: 0))
    #expect(!foreign(owner: 0, parentOwner: 0, parentMode: 0o1777))   // e.g. under /Users/Shared
    // A folder others can write (its group or anyone) lets them replace the file: foreign.
    #expect(foreign(parentMode: 0o775))
    #expect(foreign(parentMode: 0o733))   // ~/Public/Drop Box
    #expect(foreign(parentMode: 0o777))
    // The sticky bit keeps others from removing or renaming the user's file: not foreign.
    #expect(!foreign(parentMode: 0o1777))
    // A file others can write could be truncated once the other copies are gone: foreign.
    #expect(foreign(fileMode: 0o664))
    #expect(foreign(fileMode: 0o646))
    #expect(!foreign(fileMode: 0o600))
}

@Test func readerMarksSharedFolderForeign() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(10)
    let own = try fx.write("own/a.bin", data: data)
    let open = try fx.write("open/a.bin", data: data)
    let group = try fx.write("group/a.bin", data: data)
    let sticky = try fx.write("sticky/a.bin", data: data)
    let writable = try fx.write("own/writable.bin", data: data)
    chmod(fx.root.path + "/open", 0o777)
    chmod(fx.root.path + "/group", 0o775)
    chmod(fx.root.path + "/sticky", 0o1777)
    chmod(writable.path, 0o666)
    defer { for name in ["open", "group", "sticky"] { chmod(fx.root.path + "/" + name, 0o755) } }

    let reader = SystemFileContentReader()
    #expect(reader.attributes(own.path)?.isForeign == false)
    #expect(reader.attributes(open.path)?.isForeign == true)
    #expect(reader.attributes(group.path)?.isForeign == true)
    #expect(reader.attributes(sticky.path)?.isForeign == false)
    #expect(reader.attributes(writable.path)?.isForeign == true)
}

/// The owner and modes are read on the inode `getattrlist` read: another file at that path by
/// then (replaced between the two reads) gives no answer, as a changed file does.
@Test func foreignnessNeedsTheSameInode() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let file = try fx.write("own/a.bin", data: randomData(10))
    var info = stat()
    #expect(lstat(file.path, &info) == 0)
    #expect(SystemFileContentReader.foreignness(file.path, inode: UInt64(info.st_ino)) == false)
    #expect(SystemFileContentReader.foreignness(file.path, inode: UInt64(info.st_ino) + 1) == nil)
    #expect(SystemFileContentReader.foreignness(fx.root.path + "/own/gone.bin", inode: UInt64(info.st_ino)) == nil)
}

@Test func finderNeverKeepsForeignCopy() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(2_000_000)
    // By rule B Documents/a.bin would be the original; another user's copy there must not be.
    let theirs = try fx.write("Documents/a.bin", data: data)
    try fx.write("Downloads/a.bin", data: data)
    // A copy in a folder anyone can write, outside Downloads: not the original either.
    try fx.write("Shared/a.bin", data: data)
    chmod(fx.root.path + "/Shared", 0o777)
    defer { chmod(fx.root.path + "/Shared", 0o755) }

    let search = await find(try candidates(fx, ["Documents/a.bin", "Downloads/a.bin", "Shared/a.bin"]), fx,
                            reader: ForeignReader(foreign: [theirs.path]))
    let group = try #require(search.groups.first)
    #expect(suffix(group.original, fx) == "Downloads/a.bin")
    #expect(group.copies.map { suffix($0, fx) } == ["Downloads/a.bin", "Documents/a.bin", "Shared/a.bin"])
    #expect(group.copies.filter(\.record.isForeign).count == 2)
}

// MARK: - Clones and metadata

@Test func clonesShareCloneID() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(3_000_000)
    let a = try fx.write("Documents/a.bin", data: data)
    #expect(clonefile(a.path, fx.root.path + "/Documents/clone.bin", 0) == 0)
    try fx.write("Downloads/a.bin", data: data)

    let search = await find(try candidates(fx, ["Documents/a.bin", "Documents/clone.bin", "Downloads/a.bin"]), fx)
    let group = try #require(search.groups.first)
    let byName = Dictionary(uniqueKeysWithValues: group.copies.map { (suffix($0, fx), $0) })
    let clone = try #require(byName["Documents/clone.bin"])
    let plain = try #require(byName["Downloads/a.bin"])
    #expect(clone.record.cloneID == byName["Documents/a.bin"]?.record.cloneID)
    #expect(!group.isCloneOnly)
    #expect(suffix(group.original, fx).hasPrefix("Documents/"))
    // Whichever of the two clones is the original, the other is its clone.
    let otherClone = suffix(group.original, fx) == "Documents/a.bin" ? clone : byName["Documents/a.bin"]!
    #expect(!group.preselected(otherClone))
    #expect(group.preselected(plain))
    #expect(group.recoverable == 3_000_000)
}

@Test func cloneOnlyGroup() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let a = try fx.write("a.bin", data: randomData(2_000_000))
    #expect(clonefile(a.path, fx.root.path + "/b.bin", 0) == 0)

    let search = await find(try candidates(fx, ["a.bin", "b.bin"]), fx)
    let group = try #require(search.groups.first)
    #expect(group.isCloneOnly)
    #expect(group.copies.allSatisfy { !group.preselected($0) })
    #expect(group.recoverable == 0)
}

@Test func taggedCopyNotPreselected() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let data = randomData(2_000_000)
    try fx.write("Documents/a.bin", data: data)
    let tagged = try fx.write("Downloads/a.bin", data: data)
    let tag = Data("bplist00".utf8)
    #expect(tag.withUnsafeBytes {
        setxattr(tagged.path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
    } == 0)

    let search = await find(try candidates(fx, ["Documents/a.bin", "Downloads/a.bin"]), fx)
    let group = try #require(search.groups.first)
    let copy = try #require(group.copies.first { $0.path == tagged.path })
    #expect(copy.record.hasMetadata)
    #expect(!group.preselected(copy))
}

// MARK: - Groups

private func record(created: Int64, cloneID: UInt64 = 0, inode: UInt64, foreign: Bool = false) -> FileAttributes {
    FileAttributes(inode: inode, length: 5_000_000, modifiedSeconds: 0, modifiedNanoseconds: 0, created: created,
                   cloneID: cloneID == 0 ? inode : cloneID, hasMetadata: false, isForeign: foreign)
}

private func copy(_ path: String, created: Int64, node: NodeID, level: SafetyLevel = .normal,
                  inProject: Bool = false, foreign: Bool = false) -> DuplicateCopy {
    DuplicateCopy(node: node, path: path, record: record(created: created, inode: UInt64(node), foreign: foreign),
                  level: level, inProject: inProject)
}

private let y2020: Int64 = 1_577_836_800
private let y2021: Int64 = 1_609_459_200
private let y2024: Int64 = 1_704_067_200

@Test func originalRuleB() {
    let home = "/Users/u"
    let a = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Downloads/x", created: y2020, node: 1),
        copy("/Users/u/Documents/x", created: y2024, node: 2),
    ], home: home)
    #expect(a.original.path == "/Users/u/Documents/x")

    let b = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/A/x", created: y2024, node: 1),
        copy("/Users/u/B/x", created: y2021, node: 2),
    ], home: home)
    #expect(b.original.path == "/Users/u/B/x")

    let c = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Longer/x", created: y2021, node: 1),
        copy("/Users/u/Bb/x", created: y2021, node: 2),
        copy("/Users/u/Aa/x", created: y2021, node: 3),
    ], home: home)
    #expect(c.original.path == "/Users/u/Aa/x")
    // The rest in path order.
    #expect(c.copies.map(\.path) == ["/Users/u/Aa/x", "/Users/u/Bb/x", "/Users/u/Longer/x"])

    // Desktop counts as Downloads does; a folder merely named like it elsewhere does not.
    let d = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Desktop/x", created: y2020, node: 1),
        copy("/Users/u/Work/Desktop/x", created: y2024, node: 2),
    ], home: home)
    #expect(d.original.path == "/Users/u/Work/Desktop/x")
}

/// #62: a copy another user owns, or in a folder others can write, never stays as the original,
/// whatever its place or creation date, and it comes after the user's own copies.
@Test func originalNeverForeign() {
    let home = "/Users/u"
    let a = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Public/Drop Box/x", created: y2020, node: 1, foreign: true),
        copy("/Users/u/Downloads/x", created: y2024, node: 2),
    ], home: home)
    #expect(a.original.path == "/Users/u/Downloads/x")

    let b = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/A/x", created: y2020, node: 1, foreign: true),
        copy("/Users/u/Desktop/x", created: y2024, node: 2),
        copy("/Users/u/B/x", created: y2021, node: 3),
        copy("/Users/u/C/x", created: y2020, node: 4, foreign: true),
    ], home: home)
    #expect(b.original.path == "/Users/u/B/x")
    // The user's own copies first, in path order, then the foreign ones, in path order.
    #expect(b.copies.map(\.path) == ["/Users/u/B/x", "/Users/u/Desktop/x", "/Users/u/A/x", "/Users/u/C/x"])

    // Every copy foreign: rule B still picks one to show first, but the guard keeps them all, so
    // nothing is ticked and nothing counts as recoverable.
    let c = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Downloads/x", created: y2020, node: 1, foreign: true),
        copy("/Users/u/A/x", created: y2024, node: 2, foreign: true),
    ], home: home)
    #expect(c.original.path == "/Users/u/A/x")
    #expect(c.copies.allSatisfy { !c.preselected($0) })
    #expect(c.recoverable == 0)
    let search = DuplicateSearch(groups: [a, c], unreadable: 0, wasCancelled: false)
    #expect(search.recoverable == a.recoverable)
    // One own copy is enough for the others to be ticked and counted.
    #expect(a.preselected(a.copies[1]))
    #expect(a.recoverable == 5_000_000)
}

@Test func preselectionRules() {
    let group = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/Documents/x", created: y2020, node: 1),
        copy("/Users/u/Downloads/x", created: y2021, node: 2, level: .caution),
        copy("/Users/u/Code/p/x", created: y2021, node: 3, inProject: true),
        copy("/Users/u/Downloads/y", created: y2021, node: 4),
    ], home: "/Users/u")
    let byNode = Dictionary(uniqueKeysWithValues: group.copies.map { ($0.node, $0) })
    #expect(!group.preselected(byNode[1]!))
    #expect(!group.preselected(byNode[2]!))
    #expect(!group.preselected(byNode[3]!))
    #expect(group.preselected(byNode[4]!))
}

@Test func searchRemoving() {
    let group = DuplicateGroup(length: 5_000_000, copies: [
        copy("/Users/u/a", created: y2020, node: 1),
        copy("/Users/u/b", created: y2021, node: 2),
        copy("/Users/u/c", created: y2021, node: 3),
    ], home: "/Users/u")
    let search = DuplicateSearch(groups: [group], unreadable: 0, wasCancelled: false)
    #expect(search.recoverable == 10_000_000)

    let one = search.removing([3])
    #expect(one.groups.first?.copies.map(\.node) == [1, 2])
    #expect(one.recoverable == 5_000_000)

    let two = search.removing([2, 3])
    #expect(two.groups.isEmpty)
    #expect(two.recoverable == 0)
}

@Test func groupsSortedByRecoverable() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let small = randomData(2_000_000)
    let big = randomData(3_000_000)
    try fx.write("s1.bin", data: small)
    try fx.write("s2.bin", data: small)
    try fx.write("s3.bin", data: small)
    try fx.write("b1.bin", data: big)
    try fx.write("b2.bin", data: big)

    let search = await find(try candidates(fx, ["b1.bin", "b2.bin", "s1.bin", "s2.bin", "s3.bin"]), fx)
    // 2 × 2 MB recoverable beats 1 × 3 MB.
    #expect(search.groups.map(\.length) == [2_000_000, 3_000_000])
}
