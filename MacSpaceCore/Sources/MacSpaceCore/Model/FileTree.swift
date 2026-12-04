import Foundation

/// Compact struct-of-arrays tree for millions of nodes. Not thread-safe; owned by a single actor.
///
/// Names live in one UTF-8 arena (`nameBytes`), delimited by `nameEnds`, instead of one `String`
/// per node: most names are longer than the 15 bytes Swift stores inline, so per-node strings
/// would cost a heap allocation each. Strings are built on demand.
///
/// Each node also keeps a category byte and a last-use time. For a file the byte is its
/// `FileCategory`; for a directory it is the context the directory imposes on its contents, with
/// `.other` meaning "none" (the classifier never yields `.other` as a context, so that is lossless).
/// Directories additionally own a slot in `categoryBytes`, a flat table of per-category byte totals
/// kept up to date on insert, O(depth), exactly like `sizes`, and a row in `ageBytes`: byte totals
/// per `AgeBucket`, each file's bucket taken against the tree's fixed `now` (the scan start).
public final class FileTree {
    public static let root: NodeID = 0

    private var parents = ContiguousArray<Int32>()
    private var firstChildren = ContiguousArray<Int32>()
    private var nextSiblings = ContiguousArray<Int32>()
    private var sizes = ContiguousArray<UInt64>()
    private var kinds = ContiguousArray<NodeKind>()
    private var flagsStore = ContiguousArray<NodeFlags>()
    /// UTF-8 bytes of every name, in node order, exactly as given (no normalization).
    private var nameBytes = ContiguousArray<UInt8>()
    /// End offset of node `i`'s name in `nameBytes`; it starts where node `i - 1`'s ends.
    private var nameEnds = ContiguousArray<UInt32>()
    /// `FileCategory.rawValue`: a file's category, or a directory's context (`.other` = none).
    private var categories = ContiguousArray<UInt8>()
    /// A file's own `max(modification, access)` time; for a directory, the max over its subtree.
    private var lastUsedStore = ContiguousArray<UInt32>()
    /// Index of a directory's row in `categoryBytes`, -1 for anything else.
    private var dirSlots = ContiguousArray<Int32>()
    /// `categoryCount` byte totals per directory slot, indexed `slot * categoryCount + rawValue`.
    private var categoryBytes = ContiguousArray<UInt64>()
    /// `ageCount` byte totals per directory slot, indexed `slot * ageCount + AgeBucket.rawValue`.
    private var ageBytes = ContiguousArray<UInt64>()
    /// Each node's inode (`ATTR_CMN_FILEID`) as the scan read it, 0 when unknown (the root until
    /// `setInode`, hand-built nodes). `trash` compares it to tell a replaced item from the scanned one.
    private var inodes = ContiguousArray<UInt64>()
    /// Each directory's device as listed, by directory slot (`dirSlots`): its own entry's device,
    /// the root's from `setDevice`; 0 when unknown. A file is on its parent directory's device.
    private var dirDevices = ContiguousArray<Int32>()
    private let rootPath: String
    /// Seconds since 1970 that ages are measured from, fixed for the tree's life.
    public let now: UInt32

    /// How much the tree may hold: a caller filling it from outside data (`ScanStore.insert`) asks
    /// `hasRoom` first (#65). `addChild` traps only past `Limits.fieldWidths`, the last resort.
    let limits: Limits

    private static let categoryCount = FileCategory.allCases.count
    static let ageCount = AgeBucket.allCases.count

    /// How many nodes, and bytes of names, a tree holds (the root included).
    struct Limits: Sendable, Equatable {
        var nodes: Int
        var nameBytes: Int

        /// The budget of a scan, well below `fieldWidths`: typical disks hold 2–10 million nodes and
        /// at most a few hundred MB of names, and the tree costs tens of bytes per node. Tests
        /// inject smaller limits to reach it with a few entries.
        static let standard = Limits(nodes: 100_000_000, nameBytes: 1 << 30)
        /// What the fields can address, past which `addChild` traps: node IDs and the count are
        /// `Int32` (a snapshot decodes up to `Int32.max - 1` nodes), `nameEnds` offsets `UInt32`.
        static let fieldWidths = Limits(nodes: Int(Int32.max) - 1, nameBytes: Int(UInt32.max))

        /// The room for names under which the tree counts as full (`FileTree.isFull`): a millionth
        /// of the budget, at least one byte. Of the standard budget it is 1 KiB, more than the
        /// longest name a volume gives an entry (255 UTF-16 units on HFS+: up to 765 bytes).
        var leastNameRoom: Int { max(1, nameBytes >> 20) }
    }

    /// `rootCategory` is the root directory's context, `.other` for none; `rootFlags` are its flags; `now` is the time ages
    /// are measured from (seconds since 1970).
    public convenience init(rootName: String, rootPath: String, rootCategory: FileCategory = .other,
                            rootFlags: NodeFlags = [],
                            now: UInt32 = UInt32(clamping: Int64(Date().timeIntervalSince1970))) {
        self.init(rootName: rootName, rootPath: rootPath, rootCategory: rootCategory, rootFlags: rootFlags, now: now,
                  limits: .standard)
    }

    /// `init(rootName:…)` with `limits` in place of the standard budget (tests).
    init(rootName: String, rootPath: String, rootCategory: FileCategory = .other, rootFlags: NodeFlags = [],
         now: UInt32 = UInt32(clamping: Int64(Date().timeIntervalSince1970)), limits: Limits) {
        self.rootPath = rootPath
        self.now = now
        self.limits = limits
        parents.append(-1)
        firstChildren.append(-1)
        nextSiblings.append(-1)
        sizes.append(0)
        kinds.append(.directory)
        flagsStore.append(rootFlags)
        appendName(rootName)
        categories.append(rootCategory.rawValue)
        lastUsedStore.append(0)
        inodes.append(0)
        dirSlots.append(0)
        dirDevices.append(0)
        categoryBytes.append(contentsOf: repeatElement(0, count: Self.categoryCount))
        ageBytes.append(contentsOf: repeatElement(0, count: Self.ageCount))
    }

    public var count: Int { parents.count }
    /// Bumped by every change to the nodes (added, removed, resized, credited, flagged), so a
    /// caller can tell a derived result (a folder's sorted children) is still current.
    public private(set) var revision = 0

    /// Bytes held by the name arena.
    var nameArenaByteCount: Int { nameBytes.count }

    /// Whether `nodes` more nodes holding `nameBytes` bytes of names in all still fit `limits`. O(1).
    func hasRoom(nodes: Int, nameBytes: Int) -> Bool {
        nodes <= limits.nodes - count && nameBytes <= limits.nameBytes - self.nameBytes.count
    }

    /// Whether the tree is full: no room for one more node, or less than `Limits.leastNameRoom`
    /// bytes left for names, so that an entry with a long name may not fit. A scan then stops
    /// reading the folders still queued (#85): it would discard nearly all of them, and reading
    /// the rest of the disk for the few small enough to fit in what is left is wasted. O(1).
    var isFull: Bool { !hasRoom(nodes: 1, nameBytes: limits.leastNameRoom) }

    /// Adds to the directory `id` bytes that no node stands for, by category: the direct files of a
    /// folder left out for room (#85), which cost no node and no name. They count in its size and
    /// category totals and in every ancestor's, as a directory's own size does, so `remove` takes
    /// them back with it. Their ages are not kept: they count as `.unknown`, which is how
    /// `init(storage:now:)` finds them again (`sizes` and `categoryBytes` are saved). O(depth).
    func addUnlisted(_ bytes: [FileCategory: UInt64], to id: NodeID) {
        precondition(dirSlots[Int(id)] >= 0, "FileTree.addUnlisted: not a directory")
        revision &+= 1
        let ageColumn = AgeBucket.unknown.rawValue
        for (category, amount) in bytes where amount > 0 {
            let column = Int(category.rawValue)
            var p = id
            while p >= 0 {
                let i = Int(p)
                sizes[i] &+= amount
                categoryBytes[Int(dirSlots[i]) * Self.categoryCount + column] &+= amount
                ageBytes[Int(dirSlots[i]) * Self.ageCount + ageColumn] &+= amount
                p = parents[i]
            }
        }
    }

    /// Adds a node, then adds its size to `parent` and every ancestor, to their sizes, their
    /// `category` totals and the totals of `lastUsed`'s age bucket, and raises their last use to at
    /// least `lastUsed`. O(depth).
    ///
    /// For a directory `category` is the context it imposes (`.other` for none); for anything else
    /// it is the node's own category. A directory's own size, if any, counts under its context.
    /// `inode` is the object's inode as read, 0 when unknown; `device`, a directory's device as listed.
    /// Traps past `Limits.fieldWidths`; a scan stays within `limits` by asking `hasRoom` first.
    @discardableResult
    public func addChild(of parent: NodeID, name: String, kind: NodeKind,
                         allocatedSize: UInt64, flags: NodeFlags = [],
                         category: FileCategory = .other, lastUsed: UInt32 = 0, inode: UInt64 = 0,
                         device: Int32 = 0) -> NodeID {
        revision &+= 1
        precondition(count < Limits.fieldWidths.nodes, "FileTree has too many nodes")
        let id = NodeID(parents.count)
        parents.append(parent)
        firstChildren.append(-1)
        nextSiblings.append(firstChildren[Int(parent)])
        firstChildren[Int(parent)] = id
        sizes.append(allocatedSize)
        kinds.append(kind)
        flagsStore.append(flags)
        appendName(name)
        categories.append(category.rawValue)
        lastUsedStore.append(lastUsed)
        inodes.append(inode)
        let column = Int(category.rawValue)
        let ageColumn = AgeBucket(lastUsed: lastUsed, now: now).rawValue
        if kind == .directory {
            let slot = categoryBytes.count / Self.categoryCount
            precondition(slot < Int(Int32.max), "FileTree has too many directories")
            dirSlots.append(Int32(slot))
            dirDevices.append(device)
            categoryBytes.append(contentsOf: repeatElement(0, count: Self.categoryCount))
            categoryBytes[slot * Self.categoryCount + column] = allocatedSize
            ageBytes.append(contentsOf: repeatElement(0, count: Self.ageCount))
            ageBytes[slot * Self.ageCount + ageColumn] = allocatedSize
        } else {
            dirSlots.append(-1)
        }
        guard allocatedSize > 0 || lastUsed > 0 else { return id }
        var p = parent
        while p >= 0 {
            let i = Int(p)
            sizes[i] &+= allocatedSize
            categoryBytes[Int(dirSlots[i]) * Self.categoryCount + column] &+= allocatedSize
            ageBytes[Int(dirSlots[i]) * Self.ageCount + ageColumn] &+= allocatedSize
            if lastUsedStore[i] < lastUsed { lastUsedStore[i] = lastUsed }
            p = parents[i]
        }
        return id
    }

    /// Takes `id` out of the tree after it was moved to the Trash: unlinks it from its parent's
    /// children, subtracts its size, per-category bytes and per-age bytes from every ancestor
    /// (exactly what `addChild` added for it and its subtree), and marks it and its whole
    /// subtree `.removed`, so stale ids below it are recognised too. Ancestors' `lastUsed` is not
    /// lowered (it would need a subtree rescan). O(depth + siblings + subtree).
    /// Precondition: `id` exists, is not the root and is not already removed.
    public func remove(_ id: NodeID) {
        revision &+= 1
        precondition(id > Self.root && Int(id) < count, "FileTree.remove: invalid node or the root")
        precondition(!flagsStore[Int(id)].contains(.removed), "FileTree.remove: already removed")
        let i = Int(id)
        let parent = Int(parents[i])

        // Unlink from the parent's singly linked child list.
        if firstChildren[parent] == id {
            firstChildren[parent] = nextSiblings[i]
        } else {
            var c = firstChildren[parent]
            while c >= 0 {
                let next = nextSiblings[Int(c)]
                if next == id {
                    nextSiblings[Int(c)] = nextSiblings[i]
                    break
                }
                c = next
            }
        }
        nextSiblings[i] = -1

        // What the node contributed to each ancestor: a directory's own rows, or a file's size
        // under its category and age bucket (as `addChild` computed them).
        let size = sizes[i]
        var categoryDelta = [UInt64](repeating: 0, count: Self.categoryCount)
        var ageDelta = [UInt64](repeating: 0, count: Self.ageCount)
        let slot = Int(dirSlots[i])
        if slot >= 0 {
            for column in 0..<Self.categoryCount { categoryDelta[column] = categoryBytes[slot * Self.categoryCount + column] }
            for column in 0..<Self.ageCount { ageDelta[column] = ageBytes[slot * Self.ageCount + column] }
        } else {
            categoryDelta[Int(categories[i])] = size
            ageDelta[AgeBucket(lastUsed: lastUsedStore[i], now: now).rawValue] = size
        }
        var p = parent
        while p >= 0 {
            sizes[p] &-= size
            let ancestorSlot = Int(dirSlots[p])
            for column in 0..<Self.categoryCount where categoryDelta[column] != 0 {
                categoryBytes[ancestorSlot * Self.categoryCount + column] &-= categoryDelta[column]
            }
            for column in 0..<Self.ageCount where ageDelta[column] != 0 {
                ageBytes[ancestorSlot * Self.ageCount + column] &-= ageDelta[column]
            }
            p = Int(parents[p])
        }

        // Mark the subtree (its child links are kept, so it can still be walked).
        var stack = [id]
        while let n = stack.popLast() {
            flagsStore[Int(n)].insert(.removed)
            var c = firstChildren[Int(n)]
            while c >= 0 {
                stack.append(c)
                c = nextSiblings[Int(c)]
            }
        }
    }

    /// Gives `bytes` to the non-directory node `id`, as if `addChild` had added it with them: adds
    /// them to its size and to every ancestor's size, total for its category and total for its
    /// age bucket, and clears `.hardLinkDuplicate`. Used when the link that carried a hard-linked
    /// file's bytes leaves the tree and another link takes them over. O(depth).
    public func credit(_ bytes: UInt64, to id: NodeID) {
        revision &+= 1
        let i = Int(id)
        precondition(dirSlots[i] < 0, "FileTree.credit: a directory")
        flagsStore[i].remove(.hardLinkDuplicate)
        sizes[i] &+= bytes
        let column = Int(categories[i])
        let ageColumn = AgeBucket(lastUsed: lastUsedStore[i], now: now).rawValue
        var p = Int(parents[i])
        while p >= 0 {
            sizes[p] &+= bytes
            categoryBytes[Int(dirSlots[p]) * Self.categoryCount + column] &+= bytes
            ageBytes[Int(dirSlots[p]) * Self.ageCount + ageColumn] &+= bytes
            p = Int(parents[p])
        }
    }

    /// Sets the file `id`'s size to `bytes` (its local data changed: an iCloud copy removed), and
    /// moves the difference through every ancestor's size, category total and age total, exactly
    /// as if `addChild` had added it with `bytes`. O(depth).
    public func resize(_ id: NodeID, to bytes: UInt64) {
        revision &+= 1
        let i = Int(id)
        precondition(dirSlots[i] < 0, "FileTree.resize: a directory")
        let old = sizes[i]
        guard old != bytes else { return }
        sizes[i] = bytes
        let grows = bytes > old
        let delta = grows ? bytes - old : old - bytes
        let column = Int(categories[i])
        let ageColumn = AgeBucket(lastUsed: lastUsedStore[i], now: now).rawValue
        var p = Int(parents[i])
        while p >= 0 {
            let categoryIndex = Int(dirSlots[p]) * Self.categoryCount + column
            let ageIndex = Int(dirSlots[p]) * Self.ageCount + ageColumn
            if grows {
                sizes[p] &+= delta
                categoryBytes[categoryIndex] &+= delta
                ageBytes[ageIndex] &+= delta
            } else {
                sizes[p] &-= delta
                categoryBytes[categoryIndex] &-= delta
                ageBytes[ageIndex] &-= delta
            }
            p = Int(parents[p])
        }
    }

    public func insertFlags(_ flags: NodeFlags, for id: NodeID) {
        revision &+= 1
        flagsStore[Int(id)].formUnion(flags)
    }

    /// Calls `body` on every node carrying all of `flags`, in ID order. O(nodes).
    func forEachNode(with flags: NodeFlags, _ body: (NodeID) -> Void) {
        for i in flagsStore.indices where flagsStore[i].isSuperset(of: flags) { body(NodeID(i)) }
    }

    public func name(_ id: NodeID) -> String {
        nameBytes.withUnsafeBufferPointer { String(decoding: $0[nameRange(id)], as: UTF8.self) }
    }

    public func kind(_ id: NodeID) -> NodeKind { kinds[Int(id)] }
    public func size(_ id: NodeID) -> UInt64 { sizes[Int(id)] }
    public func flags(_ id: NodeID) -> NodeFlags { flagsStore[Int(id)] }

    /// A file's own last use; for a directory, the latest over its subtree (0 if unknown or empty).
    public func lastUsed(_ id: NodeID) -> UInt32 { lastUsedStore[Int(id)] }

    /// The inode the scan read for `id`; 0 = unknown.
    public func inode(_ id: NodeID) -> UInt64 { inodes[Int(id)] }

    /// Records `id`'s inode (the root's, read when the scan starts).
    public func setInode(_ inode: UInt64, for id: NodeID) { inodes[Int(id)] = inode }

    /// The directory `id`'s device as listed (0 when unknown); for anything else, its parent's.
    public func device(ofDirectory id: NodeID) -> Int32 {
        let slot = dirSlots[Int(id)]
        guard slot >= 0 else { return parents[Int(id)] >= 0 ? device(ofDirectory: parents[Int(id)]) : 0 }
        return dirDevices[Int(slot)]
    }

    /// The directory `id`'s slot, dense from 0 in the order directories were added; -1 for
    /// anything else.
    func directorySlot(_ id: NodeID) -> Int { Int(dirSlots[Int(id)]) }

    /// How many directories the tree holds (slots `0 ..< directoryCount`).
    var directoryCount: Int { dirDevices.count }

    /// Records the directory `id`'s device (the root's, read when the scan starts).
    public func setDevice(_ device: Int32, forDirectory id: NodeID) {
        let slot = dirSlots[Int(id)]
        precondition(slot >= 0, "FileTree.setDevice: not a directory")
        dirDevices[Int(slot)] = device
    }

    /// Makes room for `nodes` nodes, `directories` of them directories, with `nameBytes` bytes of
    /// names, so growing to that size copies nothing: a refresh knows the size from the snapshot.
    func reserveCapacity(nodes: Int, directories: Int, nameBytes: Int) {
        parents.reserveCapacity(nodes)
        firstChildren.reserveCapacity(nodes)
        nextSiblings.reserveCapacity(nodes)
        sizes.reserveCapacity(nodes)
        kinds.reserveCapacity(nodes)
        flagsStore.reserveCapacity(nodes)
        nameEnds.reserveCapacity(nodes)
        categories.reserveCapacity(nodes)
        lastUsedStore.reserveCapacity(nodes)
        dirSlots.reserveCapacity(nodes)
        inodes.reserveCapacity(nodes)
        self.nameBytes.reserveCapacity(nameBytes)
        dirDevices.reserveCapacity(directories)
        categoryBytes.reserveCapacity(directories * Self.categoryCount)
        ageBytes.reserveCapacity(directories * Self.ageCount)
    }

    /// The smallest capacity of the per-node, per-directory and name arrays (tests).
    var capacity: (nodes: Int, directories: Int, nameBytes: Int) {
        let nodes = [parents.capacity, firstChildren.capacity, nextSiblings.capacity, sizes.capacity, kinds.capacity,
                     flagsStore.capacity, nameEnds.capacity, categories.capacity, lastUsedStore.capacity,
                     dirSlots.capacity, inodes.capacity].min() ?? 0
        let directories = min(dirDevices.capacity, categoryBytes.capacity / Self.categoryCount,
                              ageBytes.capacity / Self.ageCount)
        return (nodes, directories, nameBytes.capacity)
    }

    // MARK: - Saving

    /// Everything the tree holds, as plain arrays (`saved()`, `init(storage:now:)`): what a
    /// `SavedScan` keeps. Copying it costs nothing until either side changes (copy-on-write).
    struct Storage: Sendable, Equatable {
        var rootPath: String
        var parents: ContiguousArray<Int32>
        var firstChildren: ContiguousArray<Int32>
        var nextSiblings: ContiguousArray<Int32>
        var sizes: ContiguousArray<UInt64>
        var kinds: ContiguousArray<NodeKind>
        var flags: ContiguousArray<NodeFlags>
        var nameBytes: ContiguousArray<UInt8>
        var nameEnds: ContiguousArray<UInt32>
        var categories: ContiguousArray<UInt8>
        var lastUsed: ContiguousArray<UInt32>
        var dirSlots: ContiguousArray<Int32>
        var categoryBytes: ContiguousArray<UInt64>
        var inodes: ContiguousArray<UInt64>
        var dirDevices: ContiguousArray<Int32>

        /// Nodes held.
        var count: Int { parents.count }
    }

    /// The tree as plain arrays. Age totals are left out: they depend on `now` and are rebuilt.
    func saved() -> Storage {
        Storage(rootPath: rootPath, parents: parents, firstChildren: firstChildren, nextSiblings: nextSiblings,
                sizes: sizes, kinds: kinds, flags: flagsStore, nameBytes: nameBytes, nameEnds: nameEnds,
                categories: categories, lastUsed: lastUsedStore, dirSlots: dirSlots, categoryBytes: categoryBytes,
                inodes: inodes, dirDevices: dirDevices)
    }

    /// A tree holding `storage`, with ages measured from `now`: each directory's age totals are
    /// rebuilt from its files' sizes and last uses, as `addChild` would have added them at `now`;
    /// the bytes a directory holds beyond its children's (`addUnlisted`) count as `.unknown`.
    /// Removed nodes add nothing (they were subtracted). Precondition: `storage` is consistent
    /// (`SavedScan`'s decoding checks it).
    init(storage: Storage, now: UInt32, limits: Limits = .standard) {
        rootPath = storage.rootPath
        self.now = now
        self.limits = limits
        parents = storage.parents
        firstChildren = storage.firstChildren
        nextSiblings = storage.nextSiblings
        sizes = storage.sizes
        kinds = storage.kinds
        flagsStore = storage.flags
        nameBytes = storage.nameBytes
        nameEnds = storage.nameEnds
        categories = storage.categories
        lastUsedStore = storage.lastUsed
        dirSlots = storage.dirSlots
        categoryBytes = storage.categoryBytes
        inodes = storage.inodes
        dirDevices = storage.dirDevices
        let ageCount = Self.ageCount
        var ages = ContiguousArray<UInt64>(repeating: 0, count: storage.dirDevices.count * ageCount)
        // Children always have larger IDs than their parent: in reverse ID order, a directory's
        // row is complete when it is added to its parent's.
        let unknown = AgeBucket.unknown.rawValue
        for i in stride(from: parents.count - 1, through: 0, by: -1) {
            guard !flagsStore[i].contains(.removed) else { continue }
            let slot = Int(dirSlots[i])
            if slot >= 0 {
                // What the directory holds beyond its children (`addUnlisted`, #85) has no age.
                var listed: UInt64 = 0
                for column in 0..<ageCount { listed &+= ages[slot * ageCount + column] }
                ages[slot * ageCount + unknown] &+= sizes[i] &- listed
            }
            guard i > 0 else { break }
            let parentRow = Int(dirSlots[Int(parents[i])]) * ageCount
            if slot >= 0 {
                for column in 0..<ageCount { ages[parentRow + column] &+= ages[slot * ageCount + column] }
            } else {
                ages[parentRow + AgeBucket(lastUsed: lastUsedStore[i], now: now).rawValue] &+= sizes[i]
            }
        }
        ageBytes = ages
    }

    /// The context a directory imposes on its contents, or nil if none (or `id` is not a directory).
    func context(_ id: NodeID) -> FileCategory? {
        guard dirSlots[Int(id)] >= 0 else { return nil }
        let category = Self.category(raw: categories[Int(id)])
        return category == .other ? nil : category
    }

    /// A file's own category; for a directory, the category holding the most bytes below it (ties
    /// go to the lower raw value), or its context while it holds no bytes (`.other` if none).
    public func dominantCategory(_ id: NodeID) -> FileCategory {
        let slot = Int(dirSlots[Int(id)])
        guard slot >= 0 else { return Self.category(raw: categories[Int(id)]) }
        let base = slot * Self.categoryCount
        var best = -1
        var bestBytes: UInt64 = 0
        for column in 0..<Self.categoryCount where categoryBytes[base + column] > bestBytes {
            best = column
            bestBytes = categoryBytes[base + column]
        }
        return best < 0 ? Self.category(raw: categories[Int(id)]) : Self.category(raw: UInt8(best))
    }

    /// Bytes per category below `id` (a file: its own size), non-zero entries only.
    public func categoryTotals(_ id: NodeID) -> [FileCategory: UInt64] {
        let slot = Int(dirSlots[Int(id)])
        guard slot >= 0 else {
            let size = sizes[Int(id)]
            return size > 0 ? [Self.category(raw: categories[Int(id)]): size] : [:]
        }
        var totals: [FileCategory: UInt64] = [:]
        let base = slot * Self.categoryCount
        for column in 0..<Self.categoryCount where categoryBytes[base + column] > 0 {
            totals[Self.category(raw: UInt8(column))] = categoryBytes[base + column]
        }
        return totals
    }

    private static func category(raw: UInt8) -> FileCategory { FileCategory(rawValue: raw) ?? .other }

    /// A file's own age bucket; for a directory, the bucket holding the most bytes below it (ties go
    /// to the more recent bucket), or `.unknown` while it holds no bytes. A folder touched by one
    /// recent file stays as old as most of what it holds; `lastUsed` keeps the latest use.
    public func dominantAgeBucket(_ id: NodeID) -> AgeBucket {
        let slot = Int(dirSlots[Int(id)])
        guard slot >= 0 else { return AgeBucket(lastUsed: lastUsedStore[Int(id)], now: now) }
        return Self.dominantAgeBucket(ageBytes[(slot * Self.ageCount)..<((slot + 1) * Self.ageCount)])
    }

    /// Bytes per age bucket below `id` (a file: its own size), non-zero entries only.
    public func ageTotals(_ id: NodeID) -> [AgeBucket: UInt64] {
        var totals = [UInt64](repeating: 0, count: Self.ageCount)
        addAgeBytes(of: id, to: &totals)
        var result: [AgeBucket: UInt64] = [:]
        for (raw, bytes) in totals.enumerated() where bytes > 0 {
            result[AgeBucket(rawValue: raw) ?? .unknown] = bytes
        }
        return result
    }

    /// Adds `id`'s bytes per age bucket to `totals` (`ageCount` entries, by raw value).
    func addAgeBytes(of id: NodeID, to totals: inout [UInt64]) {
        let slot = Int(dirSlots[Int(id)])
        guard slot >= 0 else {
            totals[AgeBucket(lastUsed: lastUsedStore[Int(id)], now: now).rawValue] &+= sizes[Int(id)]
            return
        }
        for column in 0..<Self.ageCount { totals[column] &+= ageBytes[slot * Self.ageCount + column] }
    }

    /// The bucket holding the most of `totals` (ties to the more recent one), `.unknown` if none.
    static func dominantAgeBucket<C: Collection<UInt64>>(_ totals: C) -> AgeBucket {
        var best = AgeBucket.unknown
        var bestBytes: UInt64 = 0
        for (raw, bytes) in totals.enumerated() where bytes > bestBytes {
            best = AgeBucket(rawValue: raw) ?? .unknown
            bestBytes = bytes
        }
        return best
    }

    public func parent(_ id: NodeID) -> NodeID? {
        let p = parents[Int(id)]
        return p < 0 ? nil : p
    }

    public func path(of id: NodeID) -> String {
        guard id != Self.root else { return rootPath }
        var chain: [NodeID] = []
        var cur = id
        while cur != Self.root {
            chain.append(cur)
            cur = parents[Int(cur)]
        }
        var bytes = Array(rootPath.utf8)
        if bytes.last == UInt8(ascii: "/") { bytes.removeLast() }
        nameBytes.withUnsafeBufferPointer { arena in
            for node in chain.reversed() {
                bytes.append(UInt8(ascii: "/"))
                bytes.append(contentsOf: arena[nameRange(node)])
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The node at `path`, walking from the root and matching each component's UTF-8 bytes exactly
    /// (no case folding or Unicode normalization); trailing slashes are ignored. Nil when nothing
    /// is there yet, or `path` is not `rootPath` or below it.
    public func node(atPath path: String) -> NodeID? {
        let slash = UInt8(ascii: "/")
        func trimmed(_ s: String) -> [UInt8] {
            var bytes = Array(s.utf8)
            while bytes.count > 1, bytes.last == slash { bytes.removeLast() }
            return bytes
        }
        let query = trimmed(path)
        var base = trimmed(rootPath)
        if query == base { return Self.root }
        if base == [slash] { base = [] }
        guard query.count > base.count + 1, query.starts(with: base), query[base.count] == slash else { return nil }
        var current = Self.root
        for component in query[(base.count + 1)...].split(separator: slash, omittingEmptySubsequences: false) {
            guard let next = child(of: current, named: component) else { return nil }
            current = next
        }
        return current
    }

    /// The child of `id` whose name has exactly these UTF-8 bytes (the newest if several).
    private func child(of id: NodeID, named name: ArraySlice<UInt8>) -> NodeID? {
        nameBytes.withUnsafeBufferPointer { arena in
            var c = firstChildren[Int(id)]
            while c >= 0 {
                if arena[nameRange(c)].elementsEqual(name) { return c }
                c = nextSiblings[Int(c)]
            }
            return nil
        }
    }

    /// Children sorted by size descending, then name ascending (as `String.<` orders them), then
    /// newest node first for names `String.<` considers equal.
    public func children(of id: NodeID) -> [NodeID] {
        var result: [NodeID] = []
        var c = firstChildren[Int(id)]
        while c >= 0 {
            result.append(c)
            c = nextSiblings[Int(c)]
        }
        nameBytes.withUnsafeBufferPointer { arena in
            result.sort { precedes($0, $1, arena) }
        }
        return result
    }

    /// Sorts `ids` into `children(of:)` order (size descending, then name), so a caller can pick
    /// a few children in one unsorted pass and sort only those.
    func sortLikeChildren(_ ids: inout [NodeID]) {
        nameBytes.withUnsafeBufferPointer { arena in
            ids.sort { precedes($0, $1, arena) }
        }
    }

    /// Calls `body` on every child of `id`, in no particular order, without sorting or allocating.
    func forEachChild(of id: NodeID, _ body: (NodeID) -> Void) {
        var c = firstChildren[Int(id)]
        while c >= 0 {
            body(c)
            c = nextSiblings[Int(c)]
        }
    }

    /// The first `limit` of `children(of: id)`, in the same order, found by partial selection: a
    /// bounded heap keeps the best `limit` seen so far, O(n log limit), and only those get sorted.
    public func largestChildren(of id: NodeID, limit: Int) -> [NodeID] {
        guard limit > 0 else { return [] }
        return nameBytes.withUnsafeBufferPointer { arena -> [NodeID] in
            // Max-heap on rank: the root is the worst child kept so far.
            var heap: [NodeID] = []
            heap.reserveCapacity(Swift.min(limit, 1024))
            var c = firstChildren[Int(id)]
            while c >= 0 {
                if heap.count < limit {
                    heap.append(c)
                    var i = heap.count - 1
                    while i > 0 {
                        let up = (i - 1) / 2
                        guard precedes(heap[up], heap[i], arena) else { break }
                        heap.swapAt(up, i)
                        i = up
                    }
                } else if precedes(c, heap[0], arena) {
                    heap[0] = c
                    var i = 0
                    while true {
                        let l = 2 * i + 1, r = l + 1
                        var worst = i
                        if l < heap.count, precedes(heap[worst], heap[l], arena) { worst = l }
                        if r < heap.count, precedes(heap[worst], heap[r], arena) { worst = r }
                        if worst == i { break }
                        heap.swapAt(i, worst)
                        i = worst
                    }
                }
                c = nextSiblings[Int(c)]
            }
            heap.sort { precedes($0, $1, arena) }
            return heap
        }
    }

    /// The order of `children(of:)`: a strict total order, so partial selection agrees with it.
    private func precedes(_ a: NodeID, _ b: NodeID, _ arena: UnsafeBufferPointer<UInt8>) -> Bool {
        let (sa, sb) = (sizes[Int(a)], sizes[Int(b)])
        if sa != sb { return sa > sb }
        let (na, nb) = (arena[nameRange(a)], arena[nameRange(b)])
        if Self.nameLess(na, nb) { return true }
        if Self.nameLess(nb, na) { return false }
        return a > b
    }

    public func row(_ id: NodeID) -> NodeRow {
        NodeRow(id: id, name: name(id), size: sizes[Int(id)], kind: kinds[Int(id)],
                flags: flagsStore[Int(id)], hasChildren: firstChildren[Int(id)] >= 0,
                category: dominantCategory(id), lastUsed: lastUsedStore[Int(id)],
                ageBucket: dominantAgeBucket(id))
    }

    // MARK: Name arena

    private func appendName(_ name: String) {
        nameBytes.append(contentsOf: name.utf8)
        precondition(nameBytes.count <= Limits.fieldWidths.nameBytes, "FileTree name arena exceeds 4 GiB")
        nameEnds.append(UInt32(nameBytes.count))
    }

    private func nameRange(_ id: NodeID) -> Range<Int> {
        let i = Int(id)
        return (i == 0 ? 0 : Int(nameEnds[i - 1]))..<Int(nameEnds[i])
    }

    /// `String.<` on two UTF-8 names. ASCII names (the vast majority) compare bytewise without
    /// allocating, which matches `String.<`; anything else defers to it, since it orders by
    /// canonical equivalence.
    private static func nameLess(_ a: Slice<UnsafeBufferPointer<UInt8>>,
                                 _ b: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        if a.allSatisfy({ $0 < 0x80 }) && b.allSatisfy({ $0 < 0x80 }) {
            return a.lexicographicallyPrecedes(b)
        }
        return String(decoding: a, as: UTF8.self) < String(decoding: b, as: UTF8.self)
    }
}
