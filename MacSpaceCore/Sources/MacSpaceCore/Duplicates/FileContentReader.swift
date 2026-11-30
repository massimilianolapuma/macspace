import CryptoKit
import Darwin

/// What the duplicates search reads of a file before hashing it (#42), and the record the Trash
/// guard checks a copy against later.
public struct FileAttributes: Sendable, Equatable {
    public var inode: UInt64
    /// The data fork's length in bytes (`ATTR_FILE_DATALENGTH`), whatever APFS compression does.
    public var length: UInt64
    public var modifiedSeconds: Int64
    public var modifiedNanoseconds: Int64
    /// Creation date, seconds since 1970.
    public var created: Int64
    /// `ATTR_CMNEXT_CLONEID`: equal for pure APFS clones of each other; 0 when the volume gives none.
    public var cloneID: UInt64
    /// A resource fork, Finder tags or a Finder comment: what a hash of the data fork does not see.
    public var hasMetadata: Bool
    /// Another user could remove, replace or truncate it (#62; the rule is
    /// `SystemFileContentReader.isForeign`). Such a copy is never the original while one of the
    /// user's own exists, and never the copy the Trash guard counts on to stay. Required, with no
    /// default: a record that does not say is not trusted by accident.
    public var isForeign: Bool

    public init(inode: UInt64, length: UInt64, modifiedSeconds: Int64, modifiedNanoseconds: Int64,
                created: Int64, cloneID: UInt64, hasMetadata: Bool, isForeign: Bool) {
        self.inode = inode
        self.length = length
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.created = created
        self.cloneID = cloneID
        self.hasMetadata = hasMetadata
        self.isForeign = isForeign
    }

    /// Same file, same data length, same modification time: what "unchanged since the search" means.
    public func isSameVersion(as other: FileAttributes) -> Bool {
        inode == other.inode && length == other.length && modifiedSeconds == other.modifiedSeconds
            && modifiedNanoseconds == other.modifiedNanoseconds
    }
}

/// Why a file could not be hashed.
public enum ReadFailure: Error, Sendable, Equatable {
    /// It could not be opened or read (permissions, I/O).
    case unreadable
    /// It is gone, or no longer the version its attributes described.
    case changed
    /// The calling task was cancelled.
    case cancelled
}

/// Reads files for the duplicates search; tests wrap the system one to count or disturb reads.
public protocol FileContentReader: Sendable {
    /// The attributes of the regular file at `path` (not following a final symbolic link); nil when
    /// it is gone, not a regular file, or cannot be examined.
    func attributes(_ path: String) -> FileAttributes?
    /// SHA-256 of the file's first and last 64 KiB (`partial`) or of all of it, read only while it
    /// still matches `expected` (inode, length, modification time) before and after; `progress`
    /// gets the bytes of each read.
    func hash(_ path: String, partial: Bool, expected: FileAttributes,
              progress: (UInt64) -> Void) throws(ReadFailure) -> [UInt8]
}

/// `FileContentReader` on the file system: `getattrlist`, then reads with `F_NOCACHE` (the search
/// does not push other data out of memory) that leave the access time as it was.
public struct SystemFileContentReader: FileContentReader {
    /// Bytes hashed at each end of a file for the partial hash.
    public static let partialSpan = 65_536
    /// Bytes per read for the full hash.
    public static let chunkSize = 1_048_576

    public init() {}

    public func attributes(_ path: String) -> FileAttributes? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FILEID)
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH) | attrgroup_t(ATTR_FILE_RSRCLENGTH)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        let options = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        let size = 256
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        guard getattrlist(path, &request, buffer, size, options) == 0 else { return nil }
        let length = min(Int(buffer.loadUnaligned(as: UInt32.self)), size)
        var offset = MemoryLayout<UInt32>.size
        func read<T>(_ type: T.Type) -> T? {
            guard offset + MemoryLayout<T>.size <= length else { return nil }
            let value = buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
            offset += (MemoryLayout<T>.size + 3) & ~3
            return value
        }
        guard let returned = read(attribute_set_t.self) else { return nil }
        let common = returned.commonattr
        guard common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0, let type = read(fsobj_type_t.self),
              type == fsobj_type_t(VREG.rawValue) else { return nil }
        var created = timespec()
        if common & attrgroup_t(ATTR_CMN_CRTIME) != 0 {
            guard let value = read(timespec.self) else { return nil }
            created = value
        }
        guard common & attrgroup_t(ATTR_CMN_MODTIME) != 0, let modified = read(timespec.self),
              common & attrgroup_t(ATTR_CMN_FILEID) != 0, let inode = read(UInt64.self),
              returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0, let dataLength = read(off_t.self)
        else { return nil }
        var resourceLength: off_t = 0
        if returned.fileattr & attrgroup_t(ATTR_FILE_RSRCLENGTH) != 0 {
            guard let value = read(off_t.self) else { return nil }
            resourceLength = value
        }
        var cloneID: UInt64 = 0
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 {
            guard let value = read(UInt64.self) else { return nil }
            cloneID = value
        }
        let hasMetadata = resourceLength > 0 || Self.hasAttribute(path, "com.apple.metadata:_kMDItemUserTags")
            || Self.hasAttribute(path, "com.apple.metadata:kMDItemFinderComment")
        guard let isForeign = Self.foreignness(path, inode: inode) else { return nil }
        return FileAttributes(inode: inode, length: UInt64(clamping: dataLength),
                              modifiedSeconds: Int64(modified.tv_sec), modifiedNanoseconds: Int64(modified.tv_nsec),
                              created: Int64(created.tv_sec), cloneID: cloneID, hasMetadata: hasMetadata,
                              isForeign: isForeign)
    }

    /// Whether a file is foreign to `user` (#62): another user could remove, replace or truncate it.
    /// That is when the file, or its folder (whose owner may unlink any entry, or chmod it, at any
    /// time), belongs to someone other than `user` or root; when the folder can be written by its
    /// group or anyone without the sticky bit; or when the file can be written by its group or
    /// anyone. Root is trusted: it can already remove any of the user's copies.
    static func isForeign(owner: uid_t, fileMode: mode_t, parentOwner: uid_t, parentMode: mode_t,
                          user: uid_t) -> Bool {
        func trusted(_ uid: uid_t) -> Bool { uid == user || uid == 0 }
        let others = S_IWGRP | S_IWOTH
        return !trusted(owner) || !trusted(parentOwner)
            || (parentMode & others != 0 && parentMode & S_ISVTX == 0) || fileMode & others != 0
    }

    /// `isForeign` for the file at `path`, read now for the current user through its folder's
    /// descriptor, so the folder and the entry are the ones examined together; nil when the entry
    /// is gone or is no longer the file of `inode` (replaced since `getattrlist` read it). A folder
    /// that cannot be opened or examined counts as open to others.
    static func foreignness(_ path: String, inode: UInt64) -> Bool? {
        let slash = path.lastIndex(of: "/")
        let parent = slash.map { $0 == path.startIndex ? "/" : String(path[..<$0]) } ?? "."
        let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        var file = stat()
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            guard lstat(path, &file) == 0, UInt64(file.st_ino) == inode else { return nil }
            return true
        }
        defer { close(fd) }
        guard fstatat(fd, name, &file, AT_SYMLINK_NOFOLLOW) == 0, UInt64(file.st_ino) == inode else { return nil }
        var folder = stat()
        guard fstat(fd, &folder) == 0 else { return true }
        return isForeign(owner: file.st_uid, fileMode: file.st_mode, parentOwner: folder.st_uid,
                         parentMode: folder.st_mode, user: geteuid())
    }

    private static func hasAttribute(_ path: String, _ name: String) -> Bool {
        getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    public func hash(_ path: String, partial: Bool, expected: FileAttributes,
                     progress: (UInt64) -> Void) throws(ReadFailure) -> [UInt8] {
        // The access time before opening: APFS moves it on open when it is older than the
        // modification time, and `stat` itself leaves it alone.
        var unopened = stat()
        guard lstat(path, &unopened) == 0 else { throw errno == ENOENT ? .changed : .unreadable }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ENOENT || errno == ELOOP ? .changed : .unreadable }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw .unreadable }
        guard Self.matches(before, expected), before.st_ino == unopened.st_ino else { throw .changed }
        defer { Self.restoreAccessTime(fd, unopened.st_atimespec) }

        let size = Int(before.st_size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.chunkSize, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        func readSpan(at start: Int, count: Int) throws(ReadFailure) {
            var position = start
            let end = start + count
            while position < end {
                if Task.isCancelled { throw .cancelled }
                let wanted = min(Self.chunkSize, end - position)
                let n = pread(fd, buffer, wanted, off_t(position))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw .unreadable
                }
                if n == 0 { throw .changed }   // shorter than it was: rewritten meanwhile
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
                progress(UInt64(n))
                position += n
            }
        }
        let span = Self.partialSpan
        if partial && size > 2 * span {
            try readSpan(at: 0, count: span)
            try readSpan(at: size - span, count: span)
        } else {
            try readSpan(at: 0, count: size)
        }
        var after = stat()
        guard fstat(fd, &after) == 0 else { throw .unreadable }
        guard Self.matches(after, expected) else { throw .changed }
        return Array(hasher.finalize())
    }

    /// Bytes `hash` reads of a file of `length` bytes.
    static func bytesRead(length: UInt64, partial: Bool) -> UInt64 {
        let span = UInt64(partialSpan)
        return partial && length > 2 * span ? 2 * span : length
    }

    private static func matches(_ info: stat, _ expected: FileAttributes) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && UInt64(info.st_ino) == expected.inode
            && UInt64(clamping: info.st_size) == expected.length
            && Int64(info.st_mtimespec.tv_sec) == expected.modifiedSeconds
            && Int64(info.st_mtimespec.tv_nsec) == expected.modifiedNanoseconds
    }

    private static func restoreAccessTime(_ fd: Int32, _ access: timespec) {
        var now = stat()
        guard fstat(fd, &now) == 0,
              now.st_atimespec.tv_sec != access.tv_sec || now.st_atimespec.tv_nsec != access.tv_nsec else { return }
        var times = [access, timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]
        _ = futimens(fd, &times)
    }
}
