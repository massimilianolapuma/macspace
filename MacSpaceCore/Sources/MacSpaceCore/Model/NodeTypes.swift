public enum MacSpaceCore { public static let version = "0.1.0" }

public typealias NodeID = Int32

public enum NodeKind: UInt8, Sendable { case file, directory, symlink, other }

public struct NodeFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let unreadable = NodeFlags(rawValue: 1 << 0)
    public static let dataless = NodeFlags(rawValue: 1 << 1)
    public static let mountPoint = NodeFlags(rawValue: 1 << 2)
    public static let hardLinkDuplicate = NodeFlags(rawValue: 1 << 3)
    /// A directory that is a package (bundle or library).
    public static let package = NodeFlags(rawValue: 1 << 4)
    /// Anything below a package.
    public static let insidePackage = NodeFlags(rawValue: 1 << 5)
    /// Moved to the Trash since the scan.
    public static let removed = NodeFlags(rawValue: 1 << 6)
    /// A directory the scan read only in part, counted in `ScanSummary.partlyRead`: the file system
    /// left an entry out of its listing, or the tree had no room for its entries (#65), or was full
    /// before its turn came. One left out for room holds no entry, only its direct files' bytes
    /// when it was read (`FileTree.addUnlisted`, #85).
    public static let partlyRead = NodeFlags(rawValue: 1 << 7)
}

/// What a folder's row, chart label and tooltip mark when the scan did not see all of it: one
/// mark for both, with its own words (#85).
public enum ReadGap: Sendable, Equatable {
    /// The scan could not read it (`NodeFlags.unreadable`).
    case unreadable
    /// The scan read it only in part (`NodeFlags.partlyRead`).
    case partlyRead

    /// Nil for a node the scan saw whole. Unreadable comes first: nothing of it was read.
    public init?(flags: NodeFlags) {
        if flags.contains(.unreadable) {
            self = .unreadable
        } else if flags.contains(.partlyRead) {
            self = .partlyRead
        } else {
            return nil
        }
    }
}

public struct NodeRow: Sendable, Hashable, Identifiable {
    public let id: NodeID
    public let name: String
    public let size: UInt64
    public let kind: NodeKind
    public let flags: NodeFlags
    public let hasChildren: Bool
    /// A file's category; for a directory, its dominant category (`FileTree.dominantCategory`).
    public let category: FileCategory
    /// Seconds since 1970 (0 = unknown); for a directory, the latest over its contents.
    public let lastUsed: UInt32
    /// A file's age bucket; for a directory, the bucket holding most of its bytes.
    public let ageBucket: AgeBucket
    /// The node's `SafetyVerdict` level, stamped by `ScanStore` (`.normal` until then).
    public var safety: SafetyLevel

    public init(id: NodeID, name: String, size: UInt64, kind: NodeKind, flags: NodeFlags, hasChildren: Bool,
                category: FileCategory = .other, lastUsed: UInt32 = 0, ageBucket: AgeBucket = .unknown,
                safety: SafetyLevel = .normal) {
        self.id = id
        self.name = name
        self.size = size
        self.kind = kind
        self.flags = flags
        self.hasChildren = hasChildren
        self.category = category
        self.lastUsed = lastUsed
        self.ageBucket = ageBucket
        self.safety = safety
    }
}
