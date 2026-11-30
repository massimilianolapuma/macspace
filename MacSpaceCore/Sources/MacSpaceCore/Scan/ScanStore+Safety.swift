import Foundation

/// Safety verdicts for the store's nodes (`SafetyRules` fed with facts from the tree).
extension ScanStore {
    /// Replaces the environment verdicts are judged against (apps index ready, apps launched or
    /// quit) and forgets every cached verdict.
    public func setEnvironment(_ env: SafetyEnvironment) {
        environment = env
        verdictCache.removeAll()
        ubiquity.removeAll()
        verdictEpoch &+= 1
    }

    /// Forgets every cached verdict; call it when a scan ends. The tree's own changes (`insert`,
    /// `markUnreadable`) already do this; what else moves (write access, the clock) does not.
    public func invalidateVerdicts() {
        verdictCache.removeAll()
        ubiquity.removeAll()
        verdictEpoch &+= 1
    }

    /// Drops cached verdicts after a change to the tree; free while none is cached (scan hot path).
    func dropVerdicts() {
        if !verdictCache.isEmpty { verdictCache.removeAll() }
        verdictEpoch &+= 1
    }

    /// `id`'s verdict under the current environment, computed once and cached; nil for an ID that is
    /// not in this tree.
    public func verdict(_ id: NodeID) -> SafetyVerdict? { contains(id) ? judged(id) : nil }

    /// `verdict` for an ID known to be in the tree.
    func judged(_ id: NodeID) -> SafetyVerdict {
        if let cached = verdictCache[id] { return cached }
        let verdict = SafetyRules.evaluate(facts(id), in: environment)
        verdictEvaluations += 1
        verdictCache[id] = verdict
        return verdict
    }

    /// The node at `path` (exact name bytes), or nil if the scan has not reached it or it is outside the root.
    public func node(atPath path: String) -> NodeID? { tree.node(atPath: path) }

    /// `row` with its node's safety level.
    func stamped(_ row: NodeRow) -> NodeRow {
        var row = row
        row.safety = judged(row.id).level
        return row
    }

    /// What the rules need to know about `id`, from the tree.
    func facts(_ id: NodeID) -> NodeFacts {
        let path = tree.path(of: id)
        return NodeFacts(path: path, name: tree.name(id), kind: tree.kind(id), flags: tree.flags(id),
                         size: tree.size(id), lastUsed: tree.lastUsed(id),
                         anchorLastUsed: anchorLastUsed(of: id, path: path),
                         category: tree.dominantCategory(id), isScanRoot: id == FileTree.root)
    }

    /// The last use of the `L/<location>/<name>` folder `id` is at or below (`timeAnchor`): the
    /// tree's, or what step 3 of `trash` read on disk when the tree's came from a saved scan
    /// (`anchorTimes`, #61). It is `id`'s own last use when there is no such folder, and 0 (unknown,
    /// judged recent) when that folder lies above the scan root, since its other contents were not
    /// scanned.
    func anchorLastUsed(of id: NodeID, path: String) -> UInt32 {
        switch timeAnchor(of: id, path: path) {
        case .own: tree.lastUsed(id)
        case .aboveRoot: 0
        case let .node(anchor): anchorTimes[anchor] ?? tree.lastUsed(anchor)
        }
    }

    /// Whose last use stands for `id`'s age as a leftover (`anchorLastUsed`).
    enum TimeAnchor: Equatable {
        /// `id` lies in no `L/<location>/<name>` folder: its own.
        case own
        /// That folder lies above the scan root.
        case aboveRoot
        case node(NodeID)
    }

    /// The `L/<location>/<name>` folder `id` is at or below, found with the same (case-insensitive)
    /// path match the rules use, so the two always agree on the anchor.
    func timeAnchor(of id: NodeID, path: String) -> TimeAnchor {
        let key = SafetyPaths.key(path)
        for entry in environment.paths.locations {
            guard let name = SafetyPaths.component(below: entry.path, path: path, key: key) else { continue }
            let anchorEnd = entry.path.utf8.count + 1 + name.utf8.count
            let levels = path.utf8.dropFirst(anchorEnd).count { $0 == UInt8(ascii: "/") }
            var anchor = id
            for _ in 0..<levels {
                guard let parent = tree.parent(anchor) else { return .aboveRoot }
                anchor = parent
            }
            return .node(anchor)
        }
        return .own
    }

    /// Step 3 of `trash` for a `.leftover`: its age decides it is safe, and that age is the anchor's
    /// last use, which a saved scan may have given (#61): a forged time would make a leftover used
    /// last week (caution) look years old (safe). When the verdict hangs on the time (judged with an
    /// unknown one it differs) and some listing at or above the anchor's contents came from a
    /// snapshot (`snapshotListings`), the anchor's contents are read from disk once: their latest
    /// use stands for the tree's from then on (`anchorTimes`, shown too), and the verdict is judged
    /// again with it. Any other verdict is returned as it is; nil past `deadline`.
    func leftoverVerdict(_ id: NodeID, verdict: SafetyVerdict, deadline: ContinuousClock.Instant) -> SafetyVerdict? {
        guard verdict.reason == .leftover else { return verdict }
        let path = tree.path(of: id)
        guard case let .node(anchor) = timeAnchor(of: id, path: path), anchorTimes[anchor] == nil else { return verdict }
        let f = facts(id)
        let unknownAge = NodeFacts(path: f.path, name: f.name, kind: f.kind, flags: f.flags, size: f.size,
                                   lastUsed: f.lastUsed, anchorLastUsed: 0, category: f.category,
                                   isScanRoot: f.isScanRoot)
        guard SafetyRules.evaluate(unknownAge, in: environment) != verdict, timesFromSnapshot(anchor) else {
            return verdict
        }
        guard let time = lastUseOnDisk(anchor, deadline: deadline) else { return nil }
        anchorTimes[anchor] = time
        if time != tree.lastUsed(anchor) { dropVerdicts() }
        return SafetyRules.evaluate(facts(id), in: environment)
    }

    /// Whether `anchor`'s last use came, in part, from a saved scan's listing: its parent's (a
    /// file's own times) or one at or below it.
    private func timesFromSnapshot(_ anchor: NodeID) -> Bool {
        guard !snapshotListings.isEmpty else { return false }
        if let parent = tree.parent(anchor), isSnapshotListed(parent) { return true }
        var stack = [anchor]
        while let node = stack.popLast() {
            guard tree.kind(node) == .directory else { continue }
            if isSnapshotListed(node) { return true }
            tree.forEachChild(of: node) { stack.append($0) }
        }
        return false
    }

    /// `anchor`'s last use as the scan would read it now: a file's own, a folder's the latest of
    /// everything below it (`lastUse`, from `tree.now`). 0 (unknown, judged recent) when anything
    /// cannot be read; nil past `deadline`.
    private func lastUseOnDisk(_ anchor: NodeID, deadline: ContinuousClock.Instant) -> UInt32? {
        let path = tree.path(of: anchor)
        func use(_ entry: DirectoryEntry) -> UInt32 {
            Self.lastUse(modification: entry.modificationTime, access: entry.accessTime, now: tree.now)
        }
        guard tree.kind(anchor) == .directory else { return (try? contentDisk.stat(path)).map(use) ?? 0 }
        var latest: UInt32 = 0
        var stack = [path]
        while let folder = stack.popLast() {
            guard ContinuousClock.now < deadline else { return nil }
            guard let listing = try? contentDisk.read(folder), listing.isComplete else { return 0 }
            let prefix = folder.hasSuffix("/") ? folder : folder + "/"
            for entry in listing.entries {
                if entry.kind == .directory {
                    stack.append(prefix + entry.name)
                } else {
                    latest = max(latest, use(entry))
                }
            }
        }
        return latest
    }

    /// `path` with runs of `/` collapsed and trailing slashes removed (`/` stays `/`).
    static func canonicalRoot(_ path: String) -> String {
        var bytes: [UInt8] = []
        for byte in path.utf8 where !(byte == UInt8(ascii: "/") && bytes.last == UInt8(ascii: "/")) {
            bytes.append(byte)
        }
        while bytes.count > 1, bytes.last == UInt8(ascii: "/") { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }
}
