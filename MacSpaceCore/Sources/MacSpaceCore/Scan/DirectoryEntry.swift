import Darwin

/// One directory entry as reported by the file system, without following symbolic links.
public struct DirectoryEntry: Sendable, Equatable {
    public let name: String
    public let kind: NodeKind
    /// Bytes allocated on disk (all forks). Always 0 for directories.
    public let allocatedSize: UInt64
    public private(set) var device: Int32
    public private(set) var inode: UInt64
    public let linkCount: UInt32
    public let isMountPoint: Bool
    /// Contents live only in the cloud (`SF_DATALESS`); `allocatedSize` reflects the local footprint.
    public let isDataless: Bool
    /// Last modification, seconds since 1970 clamped to `UInt32` (0 = unknown).
    public let modificationTime: UInt32
    /// Last access, seconds since 1970 clamped to `UInt32` (0 = unknown).
    public let accessTime: UInt32
    /// Bytes that deleting this object alone would free (not shared with a clone or snapshot,
    /// `ATTR_CMNEXT_PRIVATESIZE`). Only read on request; nil when not requested or not reported.
    public let privateSize: UInt64?
    /// A firmlink (`SF_FIRMLINK`: `/Users`, `/Applications`… seen from the system volume) as a
    /// listing reports it: `inode` is then the system volume's placeholder until `read` resolves it.
    let isFirmlink: Bool

    public init(
        name: String, kind: NodeKind, allocatedSize: UInt64, device: Int32, inode: UInt64,
        linkCount: UInt32, isMountPoint: Bool, isDataless: Bool,
        modificationTime: UInt32 = 0, accessTime: UInt32 = 0, privateSize: UInt64? = nil,
        isFirmlink: Bool = false
    ) {
        self.name = name
        self.kind = kind
        self.allocatedSize = allocatedSize
        self.device = device
        self.inode = inode
        self.linkCount = linkCount
        self.isMountPoint = isMountPoint
        self.isDataless = isDataless
        self.modificationTime = modificationTime
        self.accessTime = accessTime
        self.privateSize = privateSize
        self.isFirmlink = isFirmlink
    }

    /// Takes the identity of the folder a firmlink leads to (`real`, from `stat` on its path).
    mutating func resolveFirmlink(to real: DirectoryEntry) {
        inode = real.inode
        device = real.device
    }
}

public enum DirectoryReadError: Error, Equatable {
    case permissionDenied, notFound, nameTooLong, notADirectory, other(Int32)

    init(errno code: Int32) {
        switch code {
        case EACCES, EPERM: self = .permissionDenied
        case ENOENT: self = .notFound
        case ENAMETOOLONG: self = .nameTooLong
        case ENOTDIR: self = .notADirectory
        default: self = .other(code)
        }
    }
}
