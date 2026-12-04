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
    /// Whether a file in it reached iCloud is unknown, or the scan read it, or a folder in it,
    /// only in part (`NodeFlags.partlyRead`): the tree does not hold all its files.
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
    /// `topMost` order: files and folders only, and an iCloud Drive item only when iCloud actually
    /// holds it (`SafetyEnvironment.isUbiquitous`, asked now). Never a folder the scan read only in
    /// part, nor one holding such a folder (`holdsPartlyRead`, #85): its files are not all in the
    /// tree, which could not follow what removing their local copies frees.
    public func localCopies(_ ids: Set<NodeID>) -> [LocalCopy] {
        cloudCopies(ids).filter { !holdsPartlyRead($0.node) }
    }

    /// `localCopies`, folders read in part included: `evictLocalCopies` names them as skipped.
    private func cloudCopies(_ ids: Set<NodeID>) -> [LocalCopy] {
        topMost(ids).compactMap { id in
            guard let provider = cloudProvider(ofLocalDataIn: id) else { return nil }
            let copy = LocalCopy(node: id, name: tree.name(id), path: tree.path(of: id), localBytes: tree.size(id),
                                 provider: provider)
            guard !copy.isICloud || environment.isUbiquitous(copy.path) else { return nil }
            return copy
        }
    }

    /// Whether `localCopies([id])` would list `id` (#54: the item menu offers it). Whether iCloud
    /// holds it is asked once per node and kept until the verdicts drop (`ubiquity`); the sheet's
    /// `localCopies` asks again.
    func hasLocalCopy(_ id: NodeID) -> Bool {
        guard !holdsPartlyRead(id), let provider = cloudProvider(ofLocalDataIn: id) else { return false }
        guard provider == SafetyTables.iCloudDriveName else { return true }
        if let held = ubiquity[id] { return held }
        let held = environment.isUbiquitous(tree.path(of: id))
        ubiquity[id] = held
        return held
    }

    /// Who syncs `id` when it is a file or folder judged synced by a cloud (`.cloudSynced`) that
    /// holds local data (not removed, not only in the cloud, not empty); nil otherwise.
    private func cloudProvider(ofLocalDataIn id: NodeID) -> String? {
        let flags = tree.flags(id)
        guard !flags.contains(.removed), !flags.contains(.dataless), tree.size(id) > 0,
              tree.kind(id) == .file || tree.kind(id) == .directory else { return nil }
        let verdict = judged(id)
        guard verdict.reason == .cloudSynced else { return nil }
        return verdict.owner
    }

    /// Removes the local copy of each of `ids` synced by iCloud Drive, re-checking each right
    /// before (it is iCloud's and iCloud holds it; still there and the same object; not open) and
    /// skipping with a reason whatever fails. A folder is never evicted as a whole: its regular
    /// files are listed on disk now (not taken from the tree, which can miss a file saved since or
    /// call a file cloud-only that was downloaded and edited since), every one must be uploaded,
    /// and each is evicted on its own, its upload checked again right before (review C1). Then the
    /// files' sizes are read again and the tree is updated in place. Nothing at all before the scan
    /// finished. Never deletes, never moves to the Trash.
    ///
    /// An item that is, or holds, a folder the scan read only in part is skipped as `.unverified`,
    /// untouched (#85): the files to evict are listed on disk, and those of such a folder have no
    /// node whose size could be read again, so the tree would keep bytes that are gone.
    public func evictLocalCopies(_ ids: Set<NodeID>, actions: any DiskActions, cloud: any CloudStatus,
                                 openFiles: @Sendable () -> OpenFileSet) -> EvictOutcome {
        var outcome = EvictOutcome()
        let copies = cloudCopies(ids)
        guard scanFinished else {
            outcome.skipped = copies.map { ($0.node, $0.name, .scanInProgress) }
            return outcome
        }
        let open = openFiles()
        for copy in copies {
            guard !holdsPartlyRead(copy.node) else {
                outcome.skipped.append((copy.node, copy.name, .unverified))
                continue
            }
            if let reason = evictBlocker(copy, open: open) {
                outcome.skipped.append((copy.node, copy.name, reason))
                continue
            }
            let files = Self.regularFiles(at: copy.path)
            if let reason = Self.uploadBlocker(files, cloud: cloud) {
                outcome.skipped.append((copy.node, copy.name, reason))
                continue
            }
            let before = tree.size(copy.node)
            var stopped: EvictSkip?
            for file in files {
                // Checked again right before its own eviction: the narrowest window there is.
                guard cloud.isUploaded(file) == true else {
                    stopped = cloud.isUploaded(file) == nil ? .unverified : .notUploaded
                    break
                }
                do {
                    try actions.evictLocalCopy(file)
                } catch {
                    stopped = .failed(error.localizedDescription)
                    break
                }
            }
            refreshSizes(at: copy.node)
            let after = tree.size(copy.node)
            if before > after { outcome.evicted.append((copy.node, copy.name, before - after)) }
            if let stopped { outcome.skipped.append((copy.node, copy.name, stopped)) }
        }
        if !outcome.evicted.isEmpty { dropVerdicts() }
        return outcome
    }

    /// Why `copy` may not be touched now, or nil (its files' uploads are `uploadBlocker`'s).
    private func evictBlocker(_ copy: LocalCopy, open: OpenFileSet) -> EvictSkip? {
        guard copy.isICloud else { return .notICloud(copy.provider) }
        guard environment.isUbiquitous(copy.path) else { return .notICloud(copy.provider) }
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
        return nil
    }

    /// Why not every one of `files` may lose its local copy: one not uploaded, or one whose upload
    /// is unknown; nil when all are uploaded.
    private static func uploadBlocker(_ files: [String], cloud: any CloudStatus) -> EvictSkip? {
        var unknown = false
        for file in files {
            switch cloud.isUploaded(file) {
            case false?: return .notUploaded
            case nil: unknown = true
            case true?: continue
            }
        }
        return unknown ? .unverified : nil
    }

    /// The regular files at or below `path` on disk now (the item itself when it is one), spelled
    /// from `path` (as the tree spells it), in a stable order. Symbolic links are neither followed
    /// nor listed.
    private static func regularFiles(at path: String) -> [String] {
        func isRegular(_ file: String) -> Bool {
            (try? FileManager.default.attributesOfItem(atPath: file)[.type] as? FileAttributeType) == .typeRegular
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { return isRegular(path) ? [path] : [] }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        let relative = FileManager.default.enumerator(atPath: path)?.compactMap { $0 as? String } ?? []
        return relative.map { prefix + $0 }.filter(isRegular).sorted()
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
