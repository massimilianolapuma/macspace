import Foundation
import Synchronization

/// How to bring a saved scan up to date (#33).
public enum RefreshPlan: Sendable, Equatable {
    /// Rebuild through the scanner, reading from disk only these folders (paths in the tree's
    /// spelling), the directories moved since with everything below them (by inode), and whatever
    /// the snapshot cannot vouch for (`SavedScan.listingReader`).
    case incremental(changed: Set<String>, moved: Set<UInt64> = [])
    /// Scan everything again.
    case fullScan(FullScanReason)
}

/// Why a saved scan cannot be refreshed and is scanned again in full.
public enum FullScanReason: Sendable, Equatable {
    /// Older than `SavedScan.maxRefreshAge`: history purged without a trace, and hard links
    /// changed since, are bounded by it.
    case tooOld
    /// The root folder is another one (another inode).
    case rootReplaced
    /// Full Disk Access was granted when the scan ran and is not now: changes inside protected
    /// folders may then be hidden from the history.
    case fullDiskAccessLost
    /// The scan's volume kept no history.
    case noBaseline
    /// The history cannot vouch for what changed (events dropped, another volume UUID, a timeout).
    case historyUntrusted
}

extension SavedScan {
    /// Seven days.
    public static let maxRefreshAge: UInt32 = 7 * 86_400

    /// How a refresh starts: its plan, and the history's position for the refresh's scan to
    /// record (`Scanner.scan(into:baseline:)`), taken before the history is asked what changed, so
    /// a change made meanwhile is in one or the other (or both), never in neither.
    public struct RefreshStart: Sendable, Equatable {
        public var plan: RefreshPlan
        /// Nil when the plan was decided before the history was asked, or no volume keeps one.
        public var baseline: ChangeBaseline?
    }

    /// How to refresh this scan now, for a scan confined to `devices`. The reasons are checked in
    /// `FullScanReason`'s order. Then the history's position is taken; every volume must keep the
    /// history it kept then (the same FSEvents UUID per device: a reset database, a volume that
    /// keeps none now, or renumbered devices are `.historyUntrusted`); then the history is asked,
    /// once, about the root. `rootInode` is the root's inode now.
    public func refreshStart(now: UInt32, rootInode: UInt64, hasFullDiskAccess: Bool, history: any ChangeHistory,
                             devices: Set<Int32>) -> RefreshStart {
        func fullScan(_ reason: FullScanReason, _ baseline: ChangeBaseline? = nil) -> RefreshStart {
            RefreshStart(plan: .fullScan(reason), baseline: baseline)
        }
        if now > startedAt, now - startedAt > Self.maxRefreshAge { return fullScan(.tooOld) }
        guard rootInode == self.rootInode else { return fullScan(.rootReplaced) }
        guard hasFullDiskAccess || !hadFullDiskAccess else { return fullScan(.fullDiskAccessLost) }
        guard let baseline else { return fullScan(.noBaseline) }
        let current = history.baseline(devices: devices)
        guard let current, current.deviceUUIDs == baseline.deviceUUIDs else { return fullScan(.historyUntrusted, current) }
        let answers = history.changes(since: baseline, under: [rootPath], devices: [rootPath: rootDevice])
        guard case let .folders(changed, moved) = answers[rootPath] ?? .untrusted else {
            return fullScan(.historyUntrusted, current)
        }
        return RefreshStart(plan: .incremental(changed: changed, moved: moved), baseline: current)
    }

    /// `refreshStart`'s plan, for a scan confined to the devices the saved baseline names.
    public func refreshPlan(now: UInt32, rootInode: UInt64, hasFullDiskAccess: Bool,
                            history: any ChangeHistory) -> RefreshPlan {
        refreshStart(now: now, rootInode: rootInode, hasFullDiskAccess: hasFullDiskAccess, history: history,
                     devices: Set(baseline?.deviceUUIDs.keys ?? [:].keys)).plan
    }

    /// The reader of an incremental refresh. A folder's saved listing is used when the folder
    ///   - is not in `changed`;
    ///   - is in the snapshot, reached through its parent's listing, with the request's device and
    ///     inode (a folder replaced by another at the same path differs, and only its parent was
    ///     reported changed);
    ///   - was neither unreadable, nor read in part, nor unverified (partial, never listed) there;
    ///   - has a known (non-zero) inode, as has every entry of its saved listing: 0 means "unknown",
    ///     which the Trash checks skip, so a snapshot never hands one over (#61);
    ///   - is not a directory moved since the snapshot (its inode in `moved`), nor below one: a
    ///     folder moved away, changed and moved back keeps its path and inode (#34).
    /// Everything else is read by `disk`, by default checked to be the folder the request names
    /// (`DirectoryReader.read(_:)`, #66). A saved listing gives each entry as the scan read it:
    /// a hard-link duplicate with its counted link's size, links with `linkCount` 2, a file's last
    /// use as its modification time. It is marked `isFromSnapshot` unless the store this scan was
    /// saved from had read that folder from disk itself (`snapshotListings`; a scan read from a
    /// file trusts none): the new store records it (`ScanStore.snapshotListings`) and `trash` reads
    /// it from disk, since anyone running as the user can rewrite the snapshot (#61).
    ///
    /// Folders are found by path: the reader remembers, for every subfolder of a listing it gave,
    /// which saved node it is (nil: not in the snapshot), and forgets it once that folder is asked
    /// for, so it holds only the folders still waiting to be read.
    public func listingReader(changed: Set<String>, moved: Set<UInt64> = [],
                              disk: @escaping ListingReader = Scanner.defaultReader) -> ListingReader {
        let index = SavedListings(self)
        return { request throws(DirectoryReadError) in
            let waiting = index.take(request.path)
            let forced = waiting.forced || (request.inode != 0 && moved.contains(request.inode))
            if !forced, !changed.contains(request.path), let node = waiting.node, index.vouches(for: node, request),
               let listing = index.listing(of: node) {
                index.remember(children: listing.directories, under: request.path)
                return listing.listing
            }
            let listing = try disk(request)
            index.remember(entries: listing, under: request.path, savedParent: waiting.node, forced: forced)
            return listing
        }
    }
}

/// What `listingReader` reads saved listings from; shared by the scan's concurrent reads.
private final class SavedListings: Sendable {
    let tree: FileTree.Storage
    /// A folder still waiting to be read: its saved node (nil: not in the snapshot), and whether
    /// it lies below a moved directory (then it is read from disk, whatever the snapshot says).
    struct Waiting: Sendable {
        var node: NodeID?
        var forced = false
    }

    /// The folders still waiting to be read, by path.
    let waiting: Mutex<[String: Waiting]>
    /// The bytes each multiply-linked node's file carries (its counted link's size).
    let linkedSize: [NodeID: UInt64]
    let unverified: Set<NodeID>
    /// The saved folders whose listing is a snapshot's word (nil: all of them).
    let untrusted: FolderSet?

    init(_ saved: SavedScan) {
        tree = saved.tree
        untrusted = saved.snapshotListings
        var sizes: [NodeID: UInt64] = [:]
        for link in saved.hardLinks {
            let bytes = link.counted.map { saved.tree.sizes[Int($0)] } ?? 0
            for id in link.links { sizes[id] = bytes }
        }
        linkedSize = sizes
        unverified = Set(saved.unverifiedDirectories)
        waiting = Mutex([saved.rootPath: Waiting(node: FileTree.root)])
    }

    /// What is known of the folder at `path` (nothing: not named by a listing); forgotten from now on.
    func take(_ path: String) -> Waiting {
        waiting.withLock { $0.removeValue(forKey: path) } ?? Waiting()
    }

    /// Whether `node`'s saved listing can stand for the folder `request` names.
    func vouches(for node: NodeID, _ request: DirectoryRequest) -> Bool {
        let i = Int(node)
        let slot = tree.dirSlots[i]
        return slot >= 0 && tree.flags[i].isDisjoint(with: [.unreadable, .partlyRead, .removed])
            && !unverified.contains(node)
            && tree.inodes[i] != 0 && tree.inodes[i] == request.inode && tree.dirDevices[Int(slot)] == request.device
    }

    /// `node`'s saved listing, and its subfolders by name; nil when an entry's inode is unknown (0).
    func listing(of node: NodeID) -> (listing: DirectoryListing, directories: [(name: String, id: NodeID)])? {
        let device = tree.dirDevices[Int(tree.dirSlots[Int(node)])]
        var entries: [DirectoryEntry] = []
        var directories: [(name: String, id: NodeID)] = []
        var child = tree.firstChildren[Int(node)]
        while child >= 0 {
            let i = Int(child)
            defer { child = tree.nextSiblings[i] }
            guard !tree.flags[i].contains(.removed) else { continue }
            guard tree.inodes[i] != 0 else { return nil }
            let name = self.name(i)
            let kind = tree.kinds[i]
            let flags = tree.flags[i]
            let slot = tree.dirSlots[i]
            let linked = linkedSize[child]
            entries.append(DirectoryEntry(
                name: name, kind: kind, allocatedSize: kind == .directory ? 0 : linked ?? tree.sizes[i],
                device: slot >= 0 ? tree.dirDevices[Int(slot)] : device, inode: tree.inodes[i],
                linkCount: linked == nil ? 1 : 2, isMountPoint: flags.contains(.mountPoint),
                isDataless: flags.contains(.dataless), modificationTime: kind == .directory ? 0 : tree.lastUsed[i]))
            if kind == .directory { directories.append((name, child)) }
        }
        // The disk's order, as near as the tree keeps it: oldest first.
        entries.reverse()
        let fromSnapshot = untrusted?.contains(Int(tree.dirSlots[Int(node)])) ?? true
        return (DirectoryListing(entries: entries, isComplete: true, isFromSnapshot: fromSnapshot), directories)
    }

    /// Remembers the saved subfolders of a saved listing.
    func remember(children: [(name: String, id: NodeID)], under parent: String) {
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        waiting.withLock { waiting in
            for (name, id) in children { waiting[prefix + name] = Waiting(node: id) }
        }
    }

    /// Remembers, for each subfolder of a listing read from disk, the saved folder of that name
    /// under `savedParent` (nil when there is none), and whether it is `forced` to disk too.
    func remember(entries listing: DirectoryListing, under parent: String, savedParent: NodeID?, forced: Bool) {
        var saved: [String: NodeID] = [:]
        if let savedParent {
            var child = tree.firstChildren[Int(savedParent)]
            while child >= 0 {
                let i = Int(child)
                if tree.kinds[i] == .directory, !tree.flags[i].contains(.removed) { saved[name(i)] = child }
                child = tree.nextSiblings[i]
            }
        }
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        waiting.withLock { waiting in
            for entry in listing.entries where entry.kind == .directory {
                waiting[prefix + entry.name] = Waiting(node: saved[entry.name], forced: forced)
            }
        }
    }

    private func name(_ i: Int) -> String {
        let start = i == 0 ? 0 : Int(tree.nameEnds[i - 1])
        return tree.nameBytes.withUnsafeBufferPointer {
            String(decoding: $0[start..<Int(tree.nameEnds[i])], as: UTF8.self)
        }
    }
}
