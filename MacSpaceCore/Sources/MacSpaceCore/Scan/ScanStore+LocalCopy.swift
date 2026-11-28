import Foundation

/// A selected cloud-synced item that holds local data: what "Rimuovi copia locale…" lists (#39).
public struct LocalCopy: Sendable, Equatable {
    public let node: NodeID
    public let name: String
    public let path: String
    /// Bytes its local data takes (the tree's size).
    public let localBytes: UInt64
    /// Who syncs it: "iCloud Drive", or a File Provider's name ("OneDrive").
    public let provider: String
    /// Synced by iCloud Drive: its local copy can be removed (`evictLocalCopies`). Other providers
    /// offer non-provider apps no way to do it: the Finder's "Rimuovi download" does.
    public var isICloud: Bool { provider == SafetyTables.iCloudDriveName }
}

/// Why an item's local copy was not removed.
public enum EvictSkip: Sendable, Equatable {
    /// Synced by another provider (named): no public way for MacSpace to remove its local copy.
    case notICloud(String)
    /// No longer at its path.
    case gone
    /// Another object is at its path now (or its kind changed).
    case changed
    /// Open in a process now (or the open files could not be listed in full).
    case open
    /// A file in it has not reached iCloud yet: removing the local copy would lose data.
    case notUploaded
    /// Whether a file in it reached iCloud is unknown.
    case unverified
    /// The system refused, with its message.
    case failed(String)
    /// The scan has not finished (or the tree is a snapshot from an earlier launch).
    case scanInProgress
}

/// What `evictLocalCopies` did.
public struct EvictOutcome: Sendable {
    public var evicted: [(node: NodeID, name: String, freed: UInt64)] = []
    public var skipped: [(node: NodeID, name: String, reason: EvictSkip)] = []

    public init() {}
}

extension ScanStore {
    /// The top-most of `ids` judged synced by a cloud (`.cloudSynced`) that hold local data, in
    /// `topMost` order.
    public func localCopies(_ ids: Set<NodeID>) -> [LocalCopy] {
        topMost(ids).compactMap { id in
            let flags = tree.flags(id)
            guard !flags.contains(.removed), !flags.contains(.dataless), tree.size(id) > 0 else { return nil }
            let verdict = judged(id)
            guard verdict.reason == .cloudSynced, let provider = verdict.owner else { return nil }
            return LocalCopy(node: id, name: tree.name(id), path: tree.path(of: id), localBytes: tree.size(id),
                             provider: provider)
        }
    }

    /// Removes the local copy of each of `ids` synced by iCloud Drive, re-checking each right
    /// before (it is iCloud's; still there and the same object; not open; every file in it with
    /// local data uploaded) and skipping with a reason whatever fails; then reads its files' sizes
    /// on disk again and updates the tree in place. Nothing at all before the scan finished.
    /// Never deletes, never moves to the Trash.
    public func evictLocalCopies(_ ids: Set<NodeID>, actions: any DiskActions, cloud: any CloudStatus,
                                 openFiles: @Sendable () -> OpenFileSet) -> EvictOutcome {
        var outcome = EvictOutcome()
        let copies = localCopies(ids)
        guard scanFinished else {
            outcome.skipped = copies.map { ($0.node, $0.name, .scanInProgress) }
            return outcome
        }
        let open = openFiles()
        for copy in copies {
            if let reason = evictBlocker(copy, cloud: cloud, open: open) {
                outcome.skipped.append((copy.node, copy.name, reason))
                continue
            }
            let before = tree.size(copy.node)
            do {
                try actions.evictLocalCopy(copy.path)
            } catch {
                outcome.skipped.append((copy.node, copy.name, .failed(error.localizedDescription)))
                continue
            }
            refreshSizes(at: copy.node)
            let after = tree.size(copy.node)
            outcome.evicted.append((copy.node, copy.name, before > after ? before - after : 0))
        }
        if !outcome.evicted.isEmpty { dropVerdicts() }
        return outcome
    }

    /// Why `copy`'s local copy may not be removed now, or nil.
    private func evictBlocker(_ copy: LocalCopy, cloud: any CloudStatus, open: OpenFileSet) -> EvictSkip? {
        guard copy.isICloud else { return .notICloud(copy.provider) }
        let entry: DirectoryEntry
        do {
            entry = try DirectoryReader.stat(path: copy.path)
        } catch .notFound {
            return .gone
        } catch {
            return .changed
        }
        let inode = tree.inode(copy.node)
        guard entry.kind == tree.kind(copy.node), inode == 0 || entry.inode == inode else { return .changed }
        guard open.isComplete else { return .open }
        if open.use(of: copy.path, isDirectory: entry.kind == .directory) != nil { return .open }
        var unknown = false
        for file in localFiles(at: copy.node) {
            switch cloud.isUploaded(tree.path(of: file)) {
            case false?: return .notUploaded
            case nil: unknown = true
            case true?: continue
            }
        }
        return unknown ? .unverified : nil
    }

    /// The files at or below `id` that hold local data in the tree (not dataless, not removed).
    private func localFiles(at id: NodeID) -> [NodeID] {
        var files: [NodeID] = []
        var stack = [id]
        while let node = stack.popLast() {
            let flags = tree.flags(node)
            guard !flags.contains(.removed), !flags.contains(.dataless) else { continue }
            if tree.kind(node) == .directory {
                tree.forEachChild(of: node) { stack.append($0) }
            } else if tree.kind(node) == .file {
                files.append(node)
            }
        }
        return files
    }

    /// Reads each file at or below `id` on disk again and sets its size to what it takes now
    /// (marking it dataless when only its placeholder is left). A hard-link duplicate keeps its 0:
    /// its bytes are counted on another link.
    private func refreshSizes(at id: NodeID) {
        for file in localFiles(at: id) where !tree.flags(file).contains(.hardLinkDuplicate) {
            guard let entry = try? DirectoryReader.stat(path: tree.path(of: file)) else { continue }
            tree.resize(file, to: entry.allocatedSize)
            if entry.isDataless { tree.insertFlags(.dataless, for: file) }
        }
    }
}
