import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

@Test func readsFilesWithAllocatedSize() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("a.bin", bytes: 10_000)
    try fx.dir("sub")
    let listing = try DirectoryReader.read(path: fx.root.path)
    #expect(listing.isComplete)
    let entries = listing.entries
    let a = try #require(entries.first { $0.name == "a.bin" })
    let expected = try #require(try f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize)
    #expect(a.kind == .file && a.allocatedSize == UInt64(expected))
    #expect(entries.first { $0.name == "sub" }?.kind == .directory)
}
@Test func symlinkIsNotFollowed() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let big = try fx.file("big.bin", bytes: 1_000_000)
    try fx.symlink("link", to: big)
    let link = try #require(try DirectoryReader.read(path: fx.root.path).entries.first { $0.name == "link" })
    #expect(link.kind == .symlink && link.allocatedSize < 1_000_000)
}
@Test func hardLinksShareInode() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("x", bytes: 5000); try fx.hardLink("y", to: f)
    let e = try DirectoryReader.read(path: fx.root.path).entries
    let x = try #require(e.first { $0.name == "x" }), y = try #require(e.first { $0.name == "y" })
    #expect(x.inode == y.inode && x.linkCount == 2)
}
@Test func permissionDeniedThrows() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let d = try fx.dir("locked"); chmod(d.path, 0)
    #expect(throws: DirectoryReadError.permissionDenied) { try DirectoryReader.read(path: d.path) }
}
@Test func oddNamesRoundTrip() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let names = ["📦 pacco", "Caf\u{0065}\u{0301}", "line\nbreak", String(repeating: "x", count: 255)]
    for n in names { try fx.file(n, bytes: 1) }
    let got = Set(try DirectoryReader.read(path: fx.root.path).entries.map(\.name))
    for n in names { #expect(got.contains { $0.precomposedStringWithCanonicalMapping == n.precomposedStringWithCanonicalMapping }) }
}
@Test func manyEntriesBeyondOneBuffer() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<5000 { try fx.file("f\(i)", bytes: 1) }
    let listing = try DirectoryReader.read(path: fx.root.path)
    #expect(listing.entries.count == 5000 && listing.isComplete)
}

@Test func readsTimestamps() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("t.bin", bytes: 10)
    let past = Date(timeIntervalSince1970: 1_600_000_000)
    try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: f.path)
    let e = try #require(try DirectoryReader.read(path: fx.root.path).entries.first { $0.name == "t.bin" })
    #expect(e.modificationTime == 1_600_000_000)
    #expect(e.accessTime > 0)
}

@Test func statDescribesFileDirAndSymlink() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("f", bytes: 5000); let d = try fx.dir("d"); try fx.symlink("l", to: d)
    #expect(try DirectoryReader.stat(path: f.path).kind == .file)
    #expect(try DirectoryReader.stat(path: d.path).kind == .directory)
    #expect(try DirectoryReader.stat(path: fx.root.appending(path: "l").path).kind == .symlink)
}

@Test func statReportsTimestamps() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("f", bytes: 1)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: f.path)
    let e = try DirectoryReader.stat(path: f.path)
    #expect(e.modificationTime == 1_600_000_000)
    #expect(e.accessTime > 0)
}

@Test func errnoMapping() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let f = try fx.file("f", bytes: 1)
    #expect(throws: DirectoryReadError.notFound) { try DirectoryReader.read(path: fx.root.path + "/missing") }
    #expect(throws: DirectoryReadError.notADirectory) { try DirectoryReader.read(path: f.path) }
}

@Test func preCancelledReadReturnsNothing() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<10 { try fx.file("f\(i)", bytes: 1) }
    // Checks the cancellation check that runs before each batch (here, before the first).
    let listing = try await Task { withUnsafeCurrentTask { $0?.cancel() }; return try DirectoryReader.read(path: fx.root.path) }.value
    #expect(listing.entries.isEmpty && !listing.isComplete)
}

@Test func privateSizeReadIsOptIn() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("x", bytes: 10_000)
    #expect(try DirectoryReader.read(path: fx.root.path).entries.allSatisfy { $0.privateSize == nil })
    #expect(try DirectoryReader.read(path: fx.root.path, includePrivateSize: true).entries.first?.privateSize ?? 0 > 0)
}

// MARK: - Batch parsing (synthetic getattrlistbulk records)

/// One packed record as `getattrlistbulk` returns it for `ATTR_CMN_ERROR | NAME | OBJTYPE`:
/// length, returned set, error, name reference, object type, then the NUL-terminated name,
/// padded to 4 bytes. `length` overrides the length field (0, or past the buffer's end).
private func packedRecord(_ name: String, error: UInt32 = 0, length: UInt32? = nil) -> [UInt8] {
    packedRecord(nameBytes: Array(name.utf8), error: error, length: length)
}

/// `packedRecord` with the name given as raw bytes (NUL added), which need not be valid UTF-8.
private func packedRecord(nameBytes raw: [UInt8], error: UInt32 = 0, length: UInt32? = nil) -> [UInt8] {
    var bytes: [UInt8] = []
    func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes += $0 } }
    let nameBytes = raw + [0]
    let fixed = 4 + 20 + 4 + 8 + 4   // length, attribute_set_t, error, attrreference_t, objtype
    let total = (fixed + nameBytes.count + 3) & ~3
    put(length ?? UInt32(total))
    put(attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE))
    for _ in 0..<4 { put(0) }       // volattr, dirattr, fileattr, forkattr
    put(error)
    put(12)                         // attr_dataoffset: from the reference (offset 28) to the name (40)
    put(UInt32(nameBytes.count))    // attr_length, NUL included
    put(UInt32(VREG.rawValue))
    bytes += nameBytes
    bytes += [UInt8](repeating: 0, count: total - bytes.count)
    return bytes
}

private func parse(_ records: [[UInt8]], count: Int, padding: Int = 64) -> (entries: [DirectoryEntry], complete: Bool) {
    let buffer = records.flatMap { $0 } + [UInt8](repeating: 0, count: padding)
    return buffer.withUnsafeBytes { DirectoryReader.parseBatch($0, count: count) }
}

@Test func wellFormedBatchIsComplete() {
    let batch = parse([packedRecord("a"), packedRecord("bb")], count: 2)
    #expect(batch.entries.map(\.name) == ["a", "bb"] && batch.complete)
    #expect(batch.entries.allSatisfy { $0.kind == .file })
}

@Test func recordWithAnErrorMakesTheBatchIncomplete() {
    let batch = parse([packedRecord("a"), packedRecord("bad", error: UInt32(EACCES)), packedRecord("c")], count: 3)
    #expect(batch.entries.map(\.name) == ["a", "c"])
    #expect(!batch.complete)
}

@Test func zeroOrOversizedLengthStopsTheBatchIncomplete() {
    let zero = parse([packedRecord("a"), packedRecord("b", length: 0), packedRecord("c")], count: 3)
    #expect(zero.entries.map(\.name) == ["a"] && !zero.complete)
    let past = parse([packedRecord("a"), packedRecord("b", length: 10_000)], count: 2)
    #expect(past.entries.map(\.name) == ["a"] && !past.complete)
    // The call said three records but the buffer holds two, then zeros.
    let short = parse([packedRecord("a"), packedRecord("b")], count: 3)
    #expect(short.entries.map(\.name) == ["a", "b"] && !short.complete)
}

@Test func malformedRecordMakesTheBatchIncomplete() {
    // A length too small for the attributes the record says it holds.
    var cut = packedRecord("abc")
    cut.replaceSubrange(0..<4, with: [24, 0, 0, 0])
    let batch = parse([packedRecord("a"), Array(cut.prefix(24)), packedRecord("c")], count: 3)
    #expect(batch.entries.map(\.name) == ["a", "c"] && !batch.complete)
}

/// #46: in a listing of `/`, a firmlink (`/Users`, `/Applications`…) carries the system volume's
/// placeholder ID when the object type is requested; the reader gives the real folder's inode,
/// the one `stat` and FSEvents report. Fixtures cannot make firmlinks: this reads the real `/`.
@Test func listingResolvesFirmlinks() throws {
    let listing = try DirectoryReader.read(path: "/")
    let firmlinked = ["Users", "Applications", "Library", "private"]
    var checked = 0
    for entry in listing.entries where firmlinked.contains(entry.name) {
        let real = try DirectoryReader.stat(path: "/" + entry.name)
        #expect(entry.inode == real.inode, "\(entry.name)")
        #expect(entry.device == real.device, "\(entry.name)")
        #expect(entry.kind == .directory, "\(entry.name)")
        // Read by that identity, the firmlink leads to that very folder (#66: a mismatch is unreadable).
        let request = DirectoryRequest(path: "/" + entry.name, device: entry.device, inode: entry.inode)
        #expect(throws: Never.self, "\(entry.name)") { _ = try DirectoryReader.read(request) }
        checked += 1
    }
    #expect(checked == firmlinked.count)
}

// MARK: - Names that are not valid UTF-8 (#66)

@Test func nameThatIsNotValidUTF8IsFlagged() {
    // "a\xFF", a lone continuation byte, and a truncated 4-byte sequence (as long as its decoded
    // form): decoded with U+FFFD, and flagged so nothing reaches the object through that name (it
    // may name a sibling literally called "a\u{FFFD}").
    let batch = parse([packedRecord(nameBytes: [0x61, 0xFF]), packedRecord(nameBytes: [0x80, 0x62]),
                       packedRecord(nameBytes: [0xF0, 0x9F, 0x98, 0x61])], count: 3)
    #expect(batch.complete)
    #expect(batch.entries.map(\.name) == ["a\u{FFFD}", "\u{FFFD}b", "\u{FFFD}a"])
    #expect(batch.entries.allSatisfy { !$0.nameIsExact })
}

@Test func validNamesAreExactEvenWithAReplacementCharacter() {
    // U+FFFD spelled as valid UTF-8 (EF BF BD) is an ordinary name; so are multi-byte ones.
    let names = ["a\u{FFFD}", "caf\u{E9}", "📦 pacco", "plain"]
    let batch = parse(names.map { packedRecord($0) }, count: names.count)
    #expect(batch.entries.map(\.name) == names)
    #expect(batch.entries.allSatisfy { $0.nameIsExact })
}

@Test func readChecksTheFolderIsTheOneRequested() throws {
    // A folder replaced between its parent's listing and its own read: the path now leads to another
    // folder, which must not be listed as the requested one (#66).
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/old.bin", bytes: 1)
    let path = fx.root.path + "/a"
    let old = try DirectoryReader.stat(path: path)
    let request = DirectoryRequest(path: path, device: old.device, inode: old.inode)
    #expect(try DirectoryReader.read(request).entries.map(\.name) == ["old.bin"])

    try FileManager.default.moveItem(atPath: path, toPath: fx.root.path + "/moved")
    try fx.file("a/new.bin", bytes: 1)
    let new = try DirectoryReader.stat(path: path)
    try #require(new.inode != old.inode)
    #expect(throws: DirectoryReadError.replaced) { try DirectoryReader.read(request) }
    var otherDevice = request
    otherDevice.inode = new.inode
    otherDevice.device = new.device &+ 1
    #expect(throws: DirectoryReadError.replaced) { try DirectoryReader.read(otherDevice) }
    // The folder that is there now, as requested; a request without an identity checks nothing.
    #expect(try DirectoryReader.read(DirectoryRequest(path: path, device: new.device, inode: new.inode))
        .entries.map(\.name) == ["new.bin"])
    #expect(try DirectoryReader.read(DirectoryRequest(path: path, device: 0, inode: 0)).entries.map(\.name)
        == ["new.bin"])
}

/// A replaced folder, as in `readChecksTheFolderIsTheOneRequested`: its old identity, and the folder
/// now at its path.
private func replacedFolder(_ fx: Fixture) throws -> (request: DirectoryRequest, now: DirectoryEntry) {
    try fx.file("a/old.bin", bytes: 1)
    let path = fx.root.path + "/a"
    let old = try DirectoryReader.stat(path: path)
    try FileManager.default.moveItem(atPath: path, toPath: fx.root.path + "/moved")
    try fx.file("a/new.bin", bytes: 1)
    let now = try DirectoryReader.stat(path: path)
    try #require(now.inode != old.inode)
    return (DirectoryRequest(path: path, device: old.device, inode: old.inode), now)
}

@Test func volumeWithoutPersistentIDsIsCheckedByDeviceOnly() throws {
    // sshfs without use_ino, some SMB shares: inode numbers can be reissued while the scan runs, so a
    // folder read later may carry another one and still be the folder listed. Only the device counts.
    let fx = try Fixture(); defer { fx.cleanup() }
    let (request, now) = try replacedFolder(fx)
    let transient = try DirectoryReader.read(request, persistentIDs: { _, _ in false })
    #expect(transient.entries.map(\.name) == ["new.bin"])
    var elsewhere = request
    elsewhere.device = now.device &+ 1
    #expect(throws: DirectoryReadError.replaced) { try DirectoryReader.read(elsewhere, persistentIDs: { _, _ in false }) }
    #expect(throws: DirectoryReadError.replaced) { try DirectoryReader.read(request, persistentIDs: { _, _ in true }) }
}

@Test func apfsReportsPersistentObjectIDs() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let device = try DirectoryReader.stat(path: fx.root.path).device
    let fd = open(fx.root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    try #require(fd >= 0)
    defer { close(fd) }
    #expect(DirectoryReader.volumeHasPersistentIDs(device: device, descriptor: fd))
    // Asked again (now from the cache), the answer is the same.
    #expect(DirectoryReader.volumeHasPersistentIDs(device: device, descriptor: fd))
}

@Test func scannerDefaultReaderChecksTheFolderIsTheOneRequested() throws {
    // The reader the app's scans use (`Scanner(rootPath:boundary:)`) must be the checked one.
    let fx = try Fixture(); defer { fx.cleanup() }
    let (request, now) = try replacedFolder(fx)
    #expect(throws: DirectoryReadError.replaced) { try Scanner.defaultReader(request) }
    let current = DirectoryRequest(path: request.path, device: now.device, inode: now.inode)
    #expect(try Scanner.defaultReader(current).entries.map(\.name) == ["new.bin"])
}

/// A record holding only what the identity check asks for: no name, which `parseRecord` requires.
private func identityRecord(device: Int32?, inode: UInt64?) -> [UInt8] {
    var bytes: [UInt8] = []
    func put<T>(_ value: T) { withUnsafeBytes(of: value) { bytes += $0 } }
    var common = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
    if device != nil { common |= attrgroup_t(ATTR_CMN_DEVID) }
    if inode != nil { common |= attrgroup_t(ATTR_CMN_FILEID) }
    put(UInt32(4 + 20 + (device == nil ? 0 : 4) + (inode == nil ? 0 : 8)))
    put(common)
    for _ in 0..<4 { put(UInt32(0)) }
    if let device { put(device) }
    if let inode { put(inode) }
    return bytes
}

@Test func identityIsReadWithoutAName() {
    func identity(_ record: [UInt8]) -> (device: Int32, inode: UInt64?)? {
        record.withUnsafeBytes { DirectoryReader.identity(from: $0) }
    }
    let both = identity(identityRecord(device: 16_777_232, inode: 123_456_789))
    #expect(both?.device == 16_777_232 && both?.inode == 123_456_789)
    let deviceOnly = identity(identityRecord(device: 7, inode: nil))
    #expect(deviceOnly?.device == 7 && deviceOnly?.inode == nil)
    #expect(identity(identityRecord(device: nil, inode: 1)) == nil)
    #expect(identity(Array(identityRecord(device: 7, inode: 1).prefix(30))) == nil)   // cut short
}

/// One directory record with its mount status (`ATTR_DIR_MOUNTSTATUS`).
private func directoryRecord(_ name: String, mountStatus: UInt32) -> [UInt8] {
    var bytes: [UInt8] = []
    func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes += $0 } }
    let nameBytes = Array(name.utf8) + [0]
    let fixed = 4 + 20 + 8 + 4 + 4   // length, attribute_set_t, attrreference_t, objtype, mount status
    let total = (fixed + nameBytes.count + 3) & ~3
    put(UInt32(total))
    put(attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE))
    put(0); put(attrgroup_t(ATTR_DIR_MOUNTSTATUS)); put(0); put(0)   // volattr, dirattr, fileattr, forkattr
    put(16)                         // attr_dataoffset: from the reference (offset 24) to the name (40)
    put(UInt32(nameBytes.count))
    put(UInt32(VDIR.rawValue))
    put(mountStatus)
    bytes += nameBytes
    bytes += [UInt8](repeating: 0, count: total - bytes.count)
    return bytes
}

@Test func mountTriggerIsAMountPoint() {
    // An autofs trigger or NFSv4 mirror mount: listing it would mount a volume, so it is never descended.
    let batch = parse([directoryRecord("net", mountStatus: UInt32(DIR_MNTSTATUS_TRIGGER)),
                       directoryRecord("mnt", mountStatus: UInt32(DIR_MNTSTATUS_MNTPOINT)),
                       directoryRecord("plain", mountStatus: 0)], count: 3)
    #expect(batch.entries.map(\.name) == ["net", "mnt", "plain"])
    #expect(batch.entries.map(\.isMountPoint) == [true, true, false])
}

// #65: one read holds at most `DirectoryReader.Cap` of a folder, so a folder of millions of long
// names cannot cost gigabytes per read; past the cap the listing is incomplete.

@Test func listingCapIsPinned() {
    #expect(DirectoryReader.Cap.standard == DirectoryReader.Cap(entries: 2_000_000, nameBytes: 256 << 20))
}

@Test func listingStopsIncompleteAtTheEntryCap() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<5 { try fx.file("f\(i)", bytes: 1) }
    let capped = try DirectoryReader.read(path: fx.root.path, cap: DirectoryReader.Cap(entries: 3, nameBytes: 1_000))
    #expect(capped.entries.count == 3 && !capped.isComplete)
    let exact = try DirectoryReader.read(path: fx.root.path, cap: DirectoryReader.Cap(entries: 5, nameBytes: 1_000))
    #expect(exact.entries.count == 5 && exact.isComplete)
}

@Test func listingStopsIncompleteAtTheNameByteCap() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<5 { try fx.file("f\(i)", bytes: 1) }   // 2 bytes of name each
    let capped = try DirectoryReader.read(path: fx.root.path, cap: DirectoryReader.Cap(entries: 100, nameBytes: 5))
    #expect(capped.entries.count == 2 && !capped.isComplete)
    let exact = try DirectoryReader.read(path: fx.root.path, cap: DirectoryReader.Cap(entries: 100, nameBytes: 10))
    #expect(exact.entries.count == 5 && exact.isComplete)
}

@Test func scanOfAFolderPastTheListingCapReadsItInPart() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<5 { try fx.file("big/f\(i)", bytes: 1) }
    try fx.file("small/f", bytes: 1)
    let cap = DirectoryReader.Cap(entries: 3, nameBytes: 1_000)
    let scanner = Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path)) {
        path throws(DirectoryReadError) in try DirectoryReader.read(path: path, cap: cap)
    }
    let store = ScanStore(rootName: "fx", rootPath: fx.root.path, history: FakeChangeHistory(start: nil))
    let summary = await scanner.scan(into: store)
    #expect(!summary.wasCancelled && summary.partlyRead == 1)
    let big = try #require(await store.node(atPath: fx.root.path + "/big"))
    #expect(await store.unverifiedDirectories == [big])
    #expect(await store.childCount(of: big) == 3)
}

@Test func readByRequestIsCappedToo() throws {   // #65 and #66 together
    let fx = try Fixture(); defer { fx.cleanup() }
    for i in 0..<5 { try fx.file("f\(i)", bytes: 1) }
    let me = try DirectoryReader.stat(path: fx.root.path)
    let request = DirectoryRequest(path: fx.root.path, device: me.device, inode: me.inode)
    let capped = try DirectoryReader.read(request, persistentIDs: DirectoryReader.volumeHasPersistentIDs,
                                          cap: DirectoryReader.Cap(entries: 3, nameBytes: 1_000))
    #expect(capped.entries.count == 3 && !capped.isComplete)
    #expect(try DirectoryReader.read(request).entries.count == 5)
}
