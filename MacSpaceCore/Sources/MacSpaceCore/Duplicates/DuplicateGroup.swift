/// Progress of a duplicates search: bytes read out of bytes to read. `total` is first an upper
/// bound (every file of a shared length read in full) and shrinks once the partial hashes have
/// ruled files out; `done` only grows.
public struct DuplicateProgress: Sendable, Equatable {
    public var done: UInt64
    public var total: UInt64

    public init(done: UInt64, total: UInt64) {
        self.done = done
        self.total = total
    }
}

/// One copy in a group of identical files, with the attributes it had when it was hashed.
public struct DuplicateCopy: Sendable, Equatable, Identifiable {
    public let node: NodeID
    public let path: String
    public let record: FileAttributes
    public let level: SafetyLevel
    public let inProject: Bool
    public var id: NodeID { node }

    public init(node: NodeID, path: String, record: FileAttributes, level: SafetyLevel, inProject: Bool) {
        self.node = node
        self.path = path
        self.record = record
        self.level = level
        self.inProject = inProject
    }
}

/// Files with the same data (equal length and SHA-256), the "original" first (#42).
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public let length: UInt64
    /// The original, then the other copies in path order, foreign ones last.
    public let copies: [DuplicateCopy]
    /// The group's identity for the search's life (#80): its original's node at the search, kept
    /// when a trash re-picks the original, so the group stays the same row (and stays open). No
    /// other group can hold that node, so two groups never share it.
    public let id: NodeID
    private let home: String

    /// Picks the original by the owner's rule B: a copy outside `<home>/Downloads` and
    /// `<home>/Desktop`, then the oldest creation date, then the shortest path, then path order.
    /// A foreign copy (`FileAttributes.isForeign`, #62) comes after every other: its place and
    /// creation date are another user's to choose, so it is the original only when all are foreign.
    public init(length: UInt64, copies: [DuplicateCopy], home: String) {
        self.init(length: length, copies: copies, home: home, id: nil)
    }

    private init(length: UInt64, copies: [DuplicateCopy], home: String, id: NodeID?) {
        precondition(!copies.isEmpty, "DuplicateGroup: no copies")
        self.length = length
        self.home = home
        let base = home.hasSuffix("/") ? String(home.dropLast()) : home
        let easy = [base + "/Downloads/", base + "/Desktop/"]
        func rank(_ copy: DuplicateCopy) -> (Int, Int, Int64, Int, String) {
            (copy.record.isForeign ? 1 : 0, easy.contains { copy.path.hasPrefix($0) } ? 1 : 0, copy.record.created,
             copy.path.utf8.count, copy.path)
        }
        let original = copies.min { rank($0) < rank($1) }!
        let others = copies.filter { $0.node != original.node }
        self.copies = [original] + others.filter { !$0.record.isForeign }.sorted { $0.path < $1.path }
            + others.filter(\.record.isForeign).sorted { $0.path < $1.path }
        self.id = id ?? original.node
    }

    public var original: DuplicateCopy { copies[0] }

    /// Which data a copy's blocks are: pure clones share it, and a volume without clone IDs makes
    /// every file its own.
    private enum Blocks: Hashable { case clone(UInt64), file(UInt64) }
    private static func blocks(_ copy: DuplicateCopy) -> Blocks {
        copy.record.cloneID != 0 ? .clone(copy.record.cloneID) : .file(copy.record.inode)
    }

    /// Every copy is a pure clone of the others: trashing any frees nothing.
    public var isCloneOnly: Bool { Set(copies.map(Self.blocks)).count == 1 }

    /// Every copy is foreign (#62): the original is too, so the Trash guard keeps them all.
    private var isAllForeign: Bool { original.record.isForeign }

    /// Space that keeping one copy of each distinct data would free: the length for each but one;
    /// none for a group of foreign copies only, which the Trash guard never lets go.
    public var recoverable: UInt64 {
        isAllForeign ? 0 : length * UInt64(Set(copies.map(Self.blocks)).count - 1)
    }

    /// Whether `copy` starts ticked: never the original or a pure clone of it, a copy to handle
    /// with caution, one inside a project, one with metadata the others may lack, or any copy of
    /// a clone-only group or of a group of foreign copies only.
    public func preselected(_ copy: DuplicateCopy) -> Bool {
        copy.node != original.node && !isCloneOnly && !isAllForeign && Self.blocks(copy) != Self.blocks(original)
            && copy.level != .caution && !copy.inProject && !copy.record.hasMetadata
    }

    /// The group without `nodes`, its original picked again and its `id` kept; nil when fewer than
    /// two copies stay.
    func removing(_ nodes: Set<NodeID>) -> DuplicateGroup? {
        let kept = copies.filter { !nodes.contains($0.node) }
        guard kept.count >= 2 else { return nil }
        return kept.count == copies.count ? self : DuplicateGroup(length: length, copies: kept, home: home, id: id)
    }
}

/// What a duplicates search found.
public struct DuplicateSearch: Sendable, Equatable {
    /// By `recoverable`, then length, largest first, then the first path.
    public var groups: [DuplicateGroup]
    /// Files that could not be opened or read.
    public var unreadable: Int
    /// Stopped before the end: `groups` are those confirmed by then.
    public var wasCancelled: Bool

    public init(groups: [DuplicateGroup], unreadable: Int, wasCancelled: Bool) {
        self.groups = groups.sorted {
            if $0.recoverable != $1.recoverable { return $0.recoverable > $1.recoverable }
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.original.path < $1.original.path
        }
        self.unreadable = unreadable
        self.wasCancelled = wasCancelled
    }

    public var recoverable: UInt64 { groups.reduce(0) { $0 + $1.recoverable } }

    /// The search after `nodes` went to the Trash: they leave their groups, and a group left with
    /// one copy goes.
    public func removing(_ nodes: Set<NodeID>) -> DuplicateSearch {
        DuplicateSearch(groups: groups.compactMap { $0.removing(nodes) }, unreadable: unreadable,
                        wasCancelled: wasCancelled)
    }
}
