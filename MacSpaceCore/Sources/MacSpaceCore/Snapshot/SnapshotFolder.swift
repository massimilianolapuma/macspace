import Darwin
import Foundation

/// Where saved scans live (#33): one file for the startup disk, one for the last folder scanned.
/// They hold every file name of what was scanned, so they stay in the app's own cache folder,
/// readable by the user alone (#59).
///
/// The app holds Full Disk Access and the folder sits in the user's ordinary caches, so another
/// process of the user could put a link in place of the folder, of a folder above it, or of a
/// file in it. Nothing here follows one (#63): the folder is opened one component at a time with
/// `O_NOFOLLOW`, and every list, read, write, rename and delete is relative to its descriptor.
/// A link found in place of a folder is removed (never its target) and a real folder made.
public struct SnapshotFolder: Sendable {
    public let url: URL
    /// Trusted as it is (links in it are followed): the user's caches folder, or a test's.
    private let base: URL
    /// The folders below `base`, each opened without following a link.
    private let components: [String]

    /// `~/Library/Caches/com.massilp.macspace/Snapshots/`.
    public static let standard = SnapshotFolder(base: URL.cachesDirectory,
                                                components: ["com.massilp.macspace", "Snapshots"])

    public init(url: URL) {
        self.init(base: url.deletingLastPathComponent(), components: [url.lastPathComponent])
    }

    init(base: URL, components: [String]) {
        self.base = base
        self.components = components
        self.url = components.reduce(base) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// Writes `saved` atomically (a temporary file in the same folder, then a rename), replacing
    /// the snapshot of the same kind: the startup disk's, or the folder's (whichever folder it was).
    public func save(_ saved: SavedScan) throws {
        let dir = try openFolder(creating: true)
        defer { close(dir) }
        removeLeftovers(in: dir)
        let temporary = ".\(UUID().uuidString).tmp"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.lastError() }
        do {
            defer { close(fd) }
            try saved.write(toDescriptor: fd)
            guard renameat(dir, temporary, dir, Self.name(of: saved.target)) == 0 else { throw Self.lastError() }
        } catch {
            unlinkat(dir, temporary, 0)
            throw error
        }
    }

    /// The snapshot saved for `target`; nil when there is none, when it is not valid (it is then
    /// deleted), or when the folder snapshot is another folder's. That one stays: only the last
    /// folder's is kept, and it is replaced once the next folder's scan ends and is saved, not when
    /// that folder is picked (a scan of it cancelled would leave neither, #81). Whose it is comes
    /// from its header alone: another folder's is neither hashed nor decoded. A link in place of
    /// the file is deleted, never read.
    public func load(_ target: SavedScan.Target) -> SavedScan? {
        guard let dir = try? openFolder(creating: false) else { return nil }
        defer { close(dir) }
        removeLeftovers(in: dir)
        let name = Self.name(of: target)
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { unlinkat(dir, name, 0) }
            return nil
        }
        defer { close(fd) }
        guard let data = Self.mapped(fd), let stored = SavedScan.storedTarget(of: data) else {
            unlinkat(dir, name, 0)
            return nil
        }
        if stored != target {
            // Another folder's, in the folder slot: kept (above). Anything else there is not valid.
            if case .folder = stored, case .folder = target { return nil }
            unlinkat(dir, name, 0)
            return nil
        }
        guard let saved = try? SavedScan(decoding: data), saved.target == target else {
            unlinkat(dir, name, 0)
            return nil
        }
        return saved
    }

    /// Re-keys the folder snapshot of `old` to `new`, its root named `rootName`: the folder moved
    /// with its volume, renamed (#82). The same scan, saved again under the new path; false when
    /// there is no valid snapshot of `old` (as `load` judges it) or it cannot be written. Reads and
    /// writes a whole snapshot: call it off the main actor.
    public func moveFolder(from old: String, to new: String, rootName: String) -> Bool {
        guard let saved = load(.folder(path: old)) else { return false }
        return (try? save(saved.moved(to: new, rootName: rootName))) != nil
    }

    /// Deletes the folder snapshot when the folder it was taken of is gone (read from its header):
    /// at launch, so a deleted folder's file names do not stay in the caches. Another folder's,
    /// still there, stays (#81), and so does that of a folder on a volume that is not connected: it
    /// is not known to be gone (#108). A link in place of the file is deleted, never read.
    public func forgetGoneFolder() { forgetGoneFolder(isAbsent: VolumePresence.isAbsent) }

    /// `forgetGoneFolder()`, with `isAbsent` saying whether a path is on a volume not connected.
    func forgetGoneFolder(isAbsent: (String) -> Bool) {
        guard let dir = try? openFolder(creating: false) else { return }
        defer { close(dir) }
        let name = Self.name(of: .folder(path: ""))
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { unlinkat(dir, name, 0) }
            return
        }
        defer { close(fd) }
        guard let data = Self.mapped(fd), case let .folder(path) = SavedScan.storedTarget(of: data) else {
            unlinkat(dir, name, 0)
            return
        }
        // The volume first: one that mounts in between leaves the folder found, not missing. And
        // again before the delete, for one that goes in between.
        guard !isAbsent(path), Self.isGone(path), !isAbsent(path) else { return }
        unlinkat(dir, name, 0)
    }

    /// Opens the snapshot folder without following a link at any component below `base`.
    /// Creating, a link or a file in place of a folder is removed and a folder made (mode 0700);
    /// the snapshot folder is made private to the user. Not creating, a missing folder or a link
    /// fails. A folder that is not the user's fails either way.
    private func openFolder(creating: Bool) throws -> Int32 {
        if creating { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        var fd = open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.lastError() }
        for component in components {
            var next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let failure = errno
            if next < 0, creating, [ENOENT, ELOOP, ENOTDIR].contains(failure) {
                if failure != ENOENT { unlinkat(fd, component, 0) }   // the link itself, not its target
                mkdirat(fd, component, 0o700)
                next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            let error = Self.lastError()
            close(fd)
            guard next >= 0 else { throw error }
            fd = next
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid() else {
            close(fd)
            throw POSIXError(.EPERM)
        }
        if creating, info.st_mode & 0o777 != 0o700 { fchmod(fd, 0o700) }
        return fd
    }

    /// Deletes the temporary files of saves that never finished (the app quit or crashed while
    /// writing): each can be as big as a whole snapshot. Only files and links are deleted (a link
    /// itself, never what it points to); nothing is entered. A save running in this process at
    /// the same time loses its file and fails; the next scan's end saves again.
    private func removeLeftovers(in dir: Int32) {
        for name in Self.names(in: dir) where name.hasPrefix(".") && name.hasSuffix(".tmp") {
            var info = stat()
            guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let type = info.st_mode & S_IFMT
            if type == S_IFREG || type == S_IFLNK { unlinkat(dir, name, 0) }
        }
    }

    /// Nothing is at `path`. Any other failure to look (no permission, a disk or a share that does
    /// not answer) does not say so (#108).
    private static func isGone(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    private static func names(in dir: Int32) -> [String] {
        let copy = dup(dir)
        guard copy >= 0 else { return [] }
        guard let stream = fdopendir(copy) else { close(copy); return [] }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// The whole of a regular file, mapped rather than copied (a snapshot can be hundreds of MB).
    private static func mapped(_ fd: Int32) -> Data? {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        let size = Int(info.st_size)
        guard let bytes = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), bytes != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: bytes, count: size, deallocator: .custom { pointer, count in munmap(pointer, count) })
    }

    private static func name(of target: SavedScan.Target) -> String {
        switch target {
        case .startupDisk: "startup-disk.snapshot"
        case .folder: "folder.snapshot"
        }
    }

    private static func lastError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
