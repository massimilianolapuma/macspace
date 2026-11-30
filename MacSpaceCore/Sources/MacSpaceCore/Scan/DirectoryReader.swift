import Darwin
import Synchronization

/// A directory's entries, and whether they are all of them.
public struct DirectoryListing: Sendable, Equatable {
    public var entries: [DirectoryEntry]
    /// False when an entry was left out (the file system reported an error for it, or its record
    /// was malformed) or reading stopped early because the task was cancelled: the directory may
    /// hold more than `entries`.
    public var isComplete: Bool
    /// True for a saved scan's listing (`SavedScan.listingReader`), not read from disk now: it says
    /// only what the snapshot file says, which any process of the user can rewrite (#61). The
    /// scanner records such folders (`ScanStore.savedListings`) and `trash` reads them from disk.
    public var isFromSnapshot: Bool

    public init(entries: [DirectoryEntry], isComplete: Bool, isFromSnapshot: Bool = false) {
        self.entries = entries
        self.isComplete = isComplete
        self.isFromSnapshot = isFromSnapshot
    }
}

/// Reads directory entries with `getattrlistbulk(2)`: one system call returns many entries
/// together with the attributes the scanner needs, and symbolic links are never followed.
public enum DirectoryReader {
    static let bulkBufferSize = 256 * 1024

    /// `read(path:includePrivateSize:)` of `request.path`, checked to be the folder `request` names:
    /// when it carries an identity (a non-zero inode), the opened folder must be on its device, and
    /// have its inode where the volume keeps inode numbers (`volumeHasPersistentIDs`), or the read
    /// throws `.replaced` (#66). A path built from a name, or a folder replaced since its parent was
    /// listed, may lead to another folder, whose contents must not stand for it.
    public static func read(
        _ request: DirectoryRequest, includePrivateSize: Bool = false
    ) throws(DirectoryReadError) -> DirectoryListing {
        try read(request, includePrivateSize: includePrivateSize, persistentIDs: volumeHasPersistentIDs)
    }

    /// `read(_:includePrivateSize:)` with `persistentIDs` saying whether a volume (by device, with a
    /// descriptor open on it) keeps inode numbers, so tests can stand for one that does not, and at
    /// most `cap` held, as `read(path:includePrivateSize:cap:)` (#65).
    static func read(
        _ request: DirectoryRequest, includePrivateSize: Bool = false,
        persistentIDs: (_ device: Int32, _ descriptor: Int32) -> Bool, cap: Cap = .standard
    ) throws(DirectoryReadError) -> DirectoryListing {
        try read(path: request.path, expected: request.inode == 0 ? nil : (request.device, request.inode),
                 persistentIDs: persistentIDs, includePrivateSize: includePrivateSize, cap: cap)
    }

    /// Whether the volume of `device`, on which `fd` is open, keeps an object's inode number for as
    /// long as the object exists (`VOL_CAP_FMT_PERSISTENTOBJECTIDS`). APFS and HFS+ do; FUSE volumes
    /// without `use_ino` (sshfs) and some SMB shares do not: they may give an object another number
    /// once its vnode is reclaimed, so a folder read later in a scan can carry another inode than
    /// its listing gave and still be that folder. Answers are kept per device (a lock, one entry per
    /// volume); a volume that cannot be asked counts as without them, and is asked again next time.
    static func volumeHasPersistentIDs(device: Int32, descriptor fd: Int32) -> Bool {
        if let known = persistentIDs.withLock({ $0[device] }) { return known }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        let size = 4 + MemoryLayout<attribute_set_t>.size + MemoryLayout<vol_capabilities_attr_t>.size
        let answer: Bool? = withUnsafeTemporaryAllocation(byteCount: size, alignment: 8) { buffer in
            guard let base = buffer.baseAddress, fgetattrlist(fd, &request, base, size, 0) == 0 else { return nil }
            var cursor = Cursor(record: UnsafeRawBufferPointer(buffer), offset: MemoryLayout<UInt32>.size)
            guard let returned = cursor.read(attribute_set_t.self) else { return nil }
            guard returned.volattr & attrgroup_t(ATTR_VOL_CAPABILITIES) != 0,
                  let capabilities = cursor.read(vol_capabilities_attr_t.self) else { return false }
            let bit = UInt32(VOL_CAP_FMT_PERSISTENTOBJECTIDS)
            // Index VOL_CAPABILITIES_FORMAT (0): the format capabilities, and which of them are known.
            return capabilities.valid.0 & bit != 0 && capabilities.capabilities.0 & bit != 0
        }
        guard let answer else { return false }
        persistentIDs.withLock { $0[device] = answer }
        return answer
    }

    /// `volumeHasPersistentIDs`'s answers, by device.
    private static let persistentIDs = Mutex<[Int32: Bool]>([:])

    /// Lists the entries of the directory at `path` ("." and ".." are never reported).
    /// The listing is complete only when every entry the file system returned was parsed: an entry
    /// it reports a per-entry error for, or a malformed record, is left out (parsing goes on with the
    /// next record) and makes `isComplete` false; so does a record length of 0 or past the buffer,
    /// which ends its batch, since the records after it cannot be located (`parseBatch`).
    /// When the calling task is cancelled, reading stops between batches and the listing so far
    /// is returned, incomplete, without throwing. So it does past `Cap.standard` (2 million
    /// entries or 256 MiB of names), which bounds one read's memory (#65).
    /// With `includePrivateSize`, each entry also carries `privateSize` where the volume reports
    /// it; the scanner leaves it off, so its request stays exactly as without the option.
    public static func read(
        path: String, includePrivateSize: Bool = false
    ) throws(DirectoryReadError) -> DirectoryListing {
        try read(path: path, includePrivateSize: includePrivateSize, cap: .standard)
    }

    /// The most one listing holds (#65): a folder of millions of long names would otherwise cost
    /// gigabytes per read, times the reads in flight. Typical folders hold far less.
    struct Cap: Sendable, Equatable {
        var entries: Int
        /// UTF-8 bytes of all the names held.
        var nameBytes: Int

        static let standard = Cap(entries: 2_000_000, nameBytes: 256 << 20)
    }

    /// `read(path:includePrivateSize:)` holding at most `cap` (tests inject a small one).
    static func read(
        path: String, includePrivateSize: Bool = false, cap: Cap
    ) throws(DirectoryReadError) -> DirectoryListing {
        try read(path: path, expected: nil, persistentIDs: { _, _ in true }, includePrivateSize: includePrivateSize,
                 cap: cap)
    }

    /// `read(path:includePrivateSize:cap:)`, throwing `.replaced` when `expected` (device, inode) is
    /// given and the folder opened is not that one: on another device, or, where `persistentIDs`
    /// says the volume keeps inode numbers, with another inode. The descriptor that is then listed
    /// is checked, with `fgetattrlist`: the attributes (`ATTR_CMN_DEVID`, `ATTR_CMN_FILEID`) the
    /// listing that named the folder, and `stat`, report, so they compare alike on every file system.
    /// Both entry points (by path, by request) come through here, so both hold at most `cap`.
    private static func read(
        path: String, expected: (device: Int32, inode: UInt64)?, persistentIDs: (Int32, Int32) -> Bool,
        includePrivateSize: Bool, cap: Cap
    ) throws(DirectoryReadError) -> DirectoryListing {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DirectoryReadError(errno: errno) }
        defer { close(fd) }
        if let expected {
            // Scratch for one identity record (length, returned set, device, inode).
            let size = 256
            let scratch = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
            defer { scratch.deallocate() }
            let opened = try identity(descriptor: fd, buffer: scratch, size: size)
            guard opened.device == expected.device else { throw .replaced }
            if persistentIDs(expected.device, fd) {
                guard opened.inode == expected.inode else { throw .replaced }
            }
        }
        var listing = try read(descriptor: fd, includePrivateSize: includePrivateSize, cap: cap)
        // A firmlink's entry names the system volume's placeholder (#46): take the identity of the
        // folder it leads to, the one `stat`, FSEvents and every later check see. Left as listed
        // when it cannot be examined (or its name is not exact, so its path may lead elsewhere): a
        // mismatch then refuses (never allows) a move, and reading it by that identity fails.
        let base = path.hasSuffix("/") ? path : path + "/"
        for index in listing.entries.indices
        where listing.entries[index].isFirmlink && listing.entries[index].nameIsExact {
            if let real = try? stat(path: base + listing.entries[index].name),
               real.kind == listing.entries[index].kind {
                listing.entries[index].resolveFirmlink(to: real)
            }
        }
        return listing
    }

    /// The entries of the directory open for reading as `fd`, as `read(path:)` lists them, without
    /// resolving firmlinks (which needs the directory's path).
    /// At most `cap` held, as `read(path:includePrivateSize:)`.
    static func read(
        descriptor fd: Int32, includePrivateSize: Bool = false, cap: Cap = .standard
    ) throws(DirectoryReadError) -> DirectoryListing {
        var request = attributeRequest(includeError: true, includePrivateSize: includePrivateSize)
        let options = includePrivateSize ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bulkBufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var listing = DirectoryListing(entries: [], isComplete: true)
        var nameBytes = 0
        reading: while true {
            if Task.isCancelled {
                listing.isComplete = false
                break
            }
            let count = getattrlistbulk(fd, &request, buffer, bulkBufferSize, options)
            if count < 0 {
                if errno == EINTR { continue }
                throw DirectoryReadError(errno: errno)
            }
            if count == 0 { break }
            let batch = parseBatch(UnsafeRawBufferPointer(start: buffer, count: bulkBufferSize), count: Int(count))
            if !batch.complete { listing.isComplete = false }
            for entry in batch.entries {
                // Past the cap: the rest is left out, as an entry the file system failed on would be.
                let bytes = entry.name.utf8.count
                guard listing.entries.count < cap.entries, bytes <= cap.nameBytes - nameBytes else {
                    listing.isComplete = false
                    break reading
                }
                listing.entries.append(entry)
                nameBytes += bytes
            }
        }
        return listing
    }

    /// Parses the `count` packed records `getattrlistbulk` wrote at the start of `buffer`.
    /// `complete` is false when any record was left out: one reporting an error or malformed
    /// (`parseRecord` → nil), or one whose length is 0 or runs past `buffer`, which also ends the
    /// batch (the records after it cannot be located), so fewer than `count` were parsed.
    static func parseBatch(_ buffer: UnsafeRawBufferPointer, count: Int) -> (entries: [DirectoryEntry], complete: Bool) {
        var entries: [DirectoryEntry] = []
        entries.reserveCapacity(count)
        var complete = true
        var offset = 0
        for _ in 0..<max(0, count) {
            guard offset + MemoryLayout<UInt32>.size <= buffer.count else {
                complete = false
                break
            }
            let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            guard length > 0, length <= buffer.count - offset else {
                complete = false
                break
            }
            if let entry = parseRecord(UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + length)])) {
                entries.append(entry)
            } else {
                complete = false
            }
            offset += length
        }
        return (entries, complete)
    }

    /// Describes the object at `path` itself (a trailing symbolic link is not followed).
    /// For a mount point this reports the mounted volume's root, so `device` is that volume's.
    /// `includePrivateSize` works as in `read(path:includePrivateSize:)`.
    public static func stat(
        path: String, includePrivateSize: Bool = false
    ) throws(DirectoryReadError) -> DirectoryEntry {
        let options = UInt32(FSOPT_NOFOLLOW) | (includePrivateSize ? UInt32(FSOPT_ATTR_CMN_EXTENDED) : 0)
        return try describe(includePrivateSize: includePrivateSize) { request, buffer, size in
            getattrlist(path, request, buffer, size, options)
        }
    }

    /// Describes the object named `name` in the directory open as `directory` (`getattrlistat`):
    /// one lookup of one component, relative to that directory, and a symbolic link named `name`
    /// is not followed. Otherwise as `stat(path:)`.
    static func stat(name: String, in directory: Int32) throws(DirectoryReadError) -> DirectoryEntry {
        try describe(includePrivateSize: false) { request, buffer, size in
            getattrlistat(directory, name, request, buffer, size, UInt(FSOPT_NOFOLLOW))
        }
    }

    /// Describes the object open as `descriptor` (`fgetattrlist`): the one opened, whatever its
    /// path names now. Otherwise as `stat(path:)`.
    static func stat(descriptor: Int32) throws(DirectoryReadError) -> DirectoryEntry {
        try describe(includePrivateSize: false) { request, buffer, size in
            fgetattrlist(descriptor, request, buffer, size, 0)
        }
    }

    /// Runs one `getattrlist`-family `call` (request, buffer, buffer size → 0 or -1 with `errno`)
    /// and parses its single record.
    private static func describe(
        includePrivateSize: Bool, _ call: (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int) -> Int32
    ) throws(DirectoryReadError) -> DirectoryEntry {
        var request = attributeRequest(includeError: false, includePrivateSize: includePrivateSize)
        // Room for the fixed attributes plus the longest possible name (255 UTF-16 units as UTF-8).
        let size = 4096
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        let result = withUnsafeMutablePointer(to: &request) { call(UnsafeMutableRawPointer($0), buffer, size) }
        guard result == 0 else { throw DirectoryReadError(errno: errno) }
        let length = min(Int(buffer.loadUnaligned(as: UInt32.self)), size)
        guard let entry = parseRecord(UnsafeRawBufferPointer(start: buffer, count: length)) else {
            throw .other(EIO)
        }
        return entry
    }

    /// The device and inode of the object open at `fd` (`ATTR_CMN_DEVID`, `ATTR_CMN_FILEID`, nothing
    /// else), using `buffer` (`size` bytes) as scratch.
    private static func identity(
        descriptor fd: Int32, buffer: UnsafeMutableRawPointer, size: Int
    ) throws(DirectoryReadError) -> (device: Int32, inode: UInt64?) {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_FILEID)
        guard fgetattrlist(fd, &request, buffer, size, 0) == 0 else { throw DirectoryReadError(errno: errno) }
        let length = min(Int(buffer.loadUnaligned(as: UInt32.self)), size)
        guard let identity = identity(from: UnsafeRawBufferPointer(start: buffer, count: length)) else {
            throw .other(EIO)
        }
        return identity
    }

    /// Parses a record of `ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_DEVID | ATTR_CMN_FILEID`: nil when the
    /// device is missing or the record is cut short; `inode` nil when the volume did not return it.
    static func identity(from record: UnsafeRawBufferPointer) -> (device: Int32, inode: UInt64?)? {
        var cursor = Cursor(record: record, offset: MemoryLayout<UInt32>.size)
        guard let returned = cursor.read(attribute_set_t.self),
              returned.commonattr & attrgroup_t(ATTR_CMN_DEVID) != 0,
              let device = cursor.read(dev_t.self) else { return nil }
        guard returned.commonattr & attrgroup_t(ATTR_CMN_FILEID) != 0 else { return (device, nil) }
        guard let inode = cursor.read(UInt64.self) else { return nil }
        return (device, inode)
    }

    // MARK: - Attribute buffer

    private static let commonAttributes: attrgroup_t =
        attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID)
        | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_ACCTIME)
        | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)

    /// `includePrivateSize` adds `ATTR_CMNEXT_PRIVATESIZE` to `forkattr`, which the call must
    /// reinterpret as extended common attributes (`FSOPT_ATTR_CMN_EXTENDED`).
    private static func attributeRequest(includeError: Bool, includePrivateSize: Bool) -> attrlist {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        // ATTR_CMN_ERROR is only valid for getattrlistbulk.
        request.commonattr = commonAttributes | (includeError ? attrgroup_t(ATTR_CMN_ERROR) : 0)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        if includePrivateSize { request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) }
        return request
    }

    /// Parses one packed record: `UInt32` length, `attribute_set_t` of returned attributes, then
    /// `ATTR_CMN_ERROR` (when returned), then each returned attribute in bit order — common, dir,
    /// file, then extended common (`forkattr`, only ever requested as such) — each starting on a
    /// 4-byte boundary. Attributes not in the returned set are absent.
    /// Returns nil for records that report an error or are malformed (`read` then marks its
    /// listing incomplete). A name that is not valid UTF-8 is decoded with U+FFFD in place of the
    /// invalid bytes and the entry says so (`nameIsExact` false).
    static func parseRecord(_ record: UnsafeRawBufferPointer) -> DirectoryEntry? {
        var cursor = Cursor(record: record, offset: MemoryLayout<UInt32>.size)
        guard let returned = cursor.read(attribute_set_t.self) else { return nil }
        let common = returned.commonattr

        if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
            guard let error = cursor.read(UInt32.self), error == 0 else { return nil }
        }

        // attr_dataoffset is relative to the attrreference_t itself.
        let nameRefOffset = cursor.offset
        guard common & attrgroup_t(ATTR_CMN_NAME) != 0,
              let nameRef = cursor.read(attrreference_t.self),
              let (name, nameIsExact) = decodeName(record, at: nameRefOffset + Int(nameRef.attr_dataoffset),
                                                   length: Int(nameRef.attr_length))
        else { return nil }

        var device: Int32 = 0
        if common & attrgroup_t(ATTR_CMN_DEVID) != 0 {
            guard let value = cursor.read(dev_t.self) else { return nil }
            device = value
        }
        var objectType: fsobj_type_t?
        if common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            guard let value = cursor.read(fsobj_type_t.self) else { return nil }
            objectType = value
        }
        var modificationTime: UInt32 = 0
        if common & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
            guard let value = cursor.read(timespec.self) else { return nil }
            modificationTime = clampedSeconds(value)
        }
        var accessTime: UInt32 = 0
        if common & attrgroup_t(ATTR_CMN_ACCTIME) != 0 {
            guard let value = cursor.read(timespec.self) else { return nil }
            accessTime = clampedSeconds(value)
        }
        var flags: UInt32 = 0
        if common & attrgroup_t(ATTR_CMN_FLAGS) != 0 {
            guard let value = cursor.read(UInt32.self) else { return nil }
            flags = value
        }
        var inode: UInt64 = 0
        if common & attrgroup_t(ATTR_CMN_FILEID) != 0 {
            guard let value = cursor.read(UInt64.self) else { return nil }
            inode = value
        }

        var mountStatus: UInt32 = 0
        if returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            guard let value = cursor.read(UInt32.self) else { return nil }
            mountStatus = value
        }

        var linkCount: UInt32 = 1
        if returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 {
            guard let value = cursor.read(UInt32.self) else { return nil }
            linkCount = value
        }
        var allocatedSize: UInt64 = 0
        if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
            guard let value = cursor.read(off_t.self) else { return nil }
            allocatedSize = UInt64(clamping: value)
        }

        var privateSize: UInt64?
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 {
            guard let value = cursor.read(off_t.self) else { return nil }
            privateSize = UInt64(clamping: value)
        }

        let kind = nodeKind(objectType)
        return DirectoryEntry(
            name: name,
            kind: kind,
            allocatedSize: kind == .directory ? 0 : allocatedSize,
            device: device,
            inode: inode,
            linkCount: linkCount,
            isMountPoint: mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0,
            isDataless: flags & UInt32(SF_DATALESS) != 0,
            modificationTime: modificationTime,
            accessTime: accessTime,
            privateSize: privateSize,
            isFirmlink: flags & UInt32(SF_FIRMLINK) != 0,
            nameIsExact: nameIsExact
        )
    }

    private static func clampedSeconds(_ time: timespec) -> UInt32 {
        UInt32(clamping: max(0, time.tv_sec))
    }

    /// `attr_length` counts the trailing NUL; the bytes must lie entirely inside the record.
    /// `exact` is false when the bytes are not valid UTF-8: the name is then decoded lossily (U+FFFD
    /// for each invalid sequence) and names, as a path, another object or none (#66). Valid bytes
    /// decode to themselves; invalid ones cannot (the decoded name is valid UTF-8), so comparing the
    /// two tells them apart with no allocation and a single decode (a validating initializer costs
    /// about three times as much per name).
    private static func decodeName(_ record: UnsafeRawBufferPointer, at offset: Int,
                                   length: Int) -> (name: String, exact: Bool)? {
        guard length > 0, offset >= 0, offset + length <= record.count else { return nil }
        var bytes = UnsafeRawBufferPointer(rebasing: record[offset..<(offset + length)])
        if let nul = bytes.firstIndex(of: 0) {
            bytes = UnsafeRawBufferPointer(rebasing: bytes[..<nul])
        }
        guard let source = bytes.baseAddress, !bytes.isEmpty else { return nil }
        var name = String(decoding: bytes, as: UTF8.self)
        let exact = name.utf8.count == bytes.count && name.withUTF8 { decoded in
            decoded.baseAddress.map { memcmp($0, source, bytes.count) == 0 } ?? false
        }
        return (name, exact)
    }

    private static func nodeKind(_ type: fsobj_type_t?) -> NodeKind {
        switch type {
        case fsobj_type_t(VREG.rawValue): .file
        case fsobj_type_t(VDIR.rawValue): .directory
        case fsobj_type_t(VLNK.rawValue): .symlink
        default: .other
        }
    }

    /// Sequential reader over a packed attribute record; each attribute occupies its size
    /// rounded up to 4 bytes. Loads are unaligned-safe (64-bit values are only 4-byte aligned).
    private struct Cursor {
        let record: UnsafeRawBufferPointer
        var offset: Int

        mutating func read<T>(_: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard offset + size <= record.count else { return nil }
            let value = record.loadUnaligned(fromByteOffset: offset, as: T.self)
            offset += (size + 3) & ~3
            return value
        }
    }
}
