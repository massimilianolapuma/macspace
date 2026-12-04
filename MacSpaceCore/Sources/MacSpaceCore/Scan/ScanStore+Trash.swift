import Darwin
import Foundation

/// Moving user-confirmed items to the Trash, re-verified right before each move.
extension ScanStore {
    /// The selection reduced to what can be moved on its own: ids that are not in the tree (stale,
    /// from another scan), the root, removed ids and ids below another selected id are dropped.
    /// Sorted by size descending, then id.
    public func topMost(_ ids: Set<NodeID>) -> [NodeID] { topMost(ids, keepingRemoved: false) }

    /// `topMost`, optionally keeping removed ids, so `trash` can report them as `.missing`.
    func topMost(_ ids: Set<NodeID>, keepingRemoved: Bool) -> [NodeID] {
        let valid = ids.filter { $0 > FileTree.root && Int($0) < tree.count }
        let kept = valid.filter { id in
            if !keepingRemoved, tree.flags(id).contains(.removed) { return false }
            var ancestor = tree.parent(id)
            while let a = ancestor {
                if valid.contains(a) { return false }
                ancestor = tree.parent(a)
            }
            return true
        }
        return kept.sorted { a, b in
            let (sa, sb) = (tree.size(a), tree.size(b))
            return sa != sb ? sa > sb : a < b
        }
    }

    /// Moves each `topMost` item of `ids` to the Trash with `actions`, after re-checking it, and
    /// takes what moved out of the tree. Every check fails closed; an item is skipped at the first
    /// one that fails. Before any item:
    /// - nothing is left after `topMost` (root, stale IDs): nothing happens, `openFiles` is not called;
    /// - the scan has not finished (`markScanFinished`): every item → `.scanInProgress`, nothing
    ///   moves and `openFiles` is not called;
    /// - otherwise `openFiles()` is called exactly once; if incomplete, every item →
    ///   `.cannotCheckOpenFiles` and nothing moves;
    /// - the current mount table is read once (`getfsstat`); if it cannot be read, every item →
    ///   `.containsUnverified` and nothing moves.
    ///
    /// Then per item, in this order:
    /// 1. removed already (it or a folder above it) → `.missing`;
    /// 2. `TrashGuard` refuses it, or the scan saw it as a mount point → `.refused`;
    /// 3. a fresh `SafetyRules` verdict (not the cache) is protected → `.protected(reason)`; a
    ///    `.leftover` whose age came from a saved scan has it read on disk first (`leftoverVerdict`,
    ///    #61; past the budget → `.tooLargeToVerify`); it
    ///    differs from the one in `expectedVerdicts` (what the user confirmed: level, reason and
    ///    owner all compared), or the map has none for it → `.verdictChanged`;
    /// 4. a folder above it, up to `/`, is a package per `packages` → `.insidePackage`;
    /// 5. it or a file inside it is open → `.openNow`;
    /// 6. a folder holding something the rules protect as a whole (Apple data, a Photos library, a
    ///    running app or its data, an essential, system or Trash folder, an unusual path), or a
    ///    running app's bundle → `.containsProtected(reason)`; a folder whose contents were not all seen
    ///    (it or a folder inside it is a mount point, unreadable, dataless, not fully listed or not
    ///    descended by the scan, or a volume is mounted at or below it right now) → `.containsUnverified`;
    /// 7. on disk (`onDisk`), walking down from the scan root by descriptor without following
    ///    links: gone (it or a folder above it) → `.missing`; another kind of object than scanned,
    ///    another object (inode) than scanned, now a mount point, on a device the scan was not
    ///    confined to, a name on disk not the tree's byte for byte (a look-alike APFS opens all the
    ///    same), or a folder above it (up to the scan root) now a link, no longer a folder, or another
    ///    folder (inode, device, name) than scanned → `.changed`; cannot be examined otherwise →
    ///    `.failed`. Inodes and folder devices are compared only where the scan recorded them (not
    ///    for nodes filled by hand). Run here too, so a replaced item reads `.changed` and step 8
    ///    never walks it;
    /// 8. a folder whose contents changed since the scan started holds something new that the
    ///    scan's rules would protect as a whole (as in step 6) → `.containsProtected(reason)`, or new
    ///    contents that cannot all be read (unlistable, listed in part, dataless, a mount point, on
    ///    another device) → `.containsUnverified`. The change history (`history`, one query per
    ///    call, from the baseline `markScanStarted` recorded) names the folders to list again;
    ///    without a baseline, or when it cannot vouch for a folder (dropped events, another volume
    ///    database), the folder's whole content on disk is read. Every folder at or below it whose
    ///    listing a refresh took from a saved scan, and that was not yet found on disk as the tree has
    ///    it, is listed from disk and held against the tree (`snapshotBlocker`): a snapshot file can
    ///    be rewritten by any process of the user, so it never stands in for the disk here (#61).
    ///    New plain content moves along with
    ///    the folder, as in the Finder. All of it within `contentBudget` per call (10 s): items not
    ///    judged by then → `.tooLargeToVerify` (snapshot listings found as the tree has them stay
    ///    checked, so a retry gets further);
    /// then, when copies a duplicates search found are moved (`groups`), the duplicates guard
    /// (`duplicateBlocker`), which reads every copy of the item's group;
    /// 9. step 7 again, last, right before the move (#58): step 8 and the guard can take seconds,
    ///    and nothing slow runs between this check and the move. The item's folder stays open;
    /// 10. `moveToTrash` throws → `.failed(error.localizedDescription)`;
    /// 11. after the move, the item is still in the folder step 9 opened, or what the system names as
    ///    its place in the Trash is another object (or no place is named) →
    ///    `.moveNotVerified(trashedPath:)`: something went, maybe not this item; the tree is left as
    ///    it was and the user is pointed at the Trash, where the Finder can put it back.
    ///
    /// `trashPreview` runs the same checks, through the same code, without steps 9 to 11: what the
    /// Trash sheet shows before the user confirms. A clean preview proves nothing here: all of it
    /// runs again.
    ///
    /// A hard-linked file whose counted link moved gives its bytes to a link still in the tree
    /// (`hardLinks`); `Moved.size` is what the root total dropped by, so it is 0 for such a link.
    ///
    /// Residuals (security review, documented):
    /// - S3 (#58): the move goes by path (`FileManager.trashItem`, so the Finder's "Put Back" works),
    ///   and the kernel resolves every component of that path again at rename time. Step 9 checks the
    ///   item and every folder above it, from the scan root down, by descriptor and without following
    ///   links, right before the move: a folder swapped for a link (or another folder) before then is
    ///   refused. This narrows the window, it does not close it: `trashItem` itself spends time
    ///   before its rename (about half a millisecond, tens of milliseconds when it first creates a
    ///   volume's Trash folder), and a swap landing then moves another object. Step 11 detects that
    ///   afterwards (the checked item still in its folder, held open, or another object in the
    ///   Trash) and says so instead of reporting a move; it cannot undo it. A network or FUSE volume
    ///   whose server answers step 9 and the move differently is caught the same way, after the
    ///   fact. Links above the scan root are followed by the move as by the scan (the root's own
    ///   inode is checked). The mount table is read once per call, without waiting (`MNT_NOWAIT`),
    ///   before step 6.
    /// - S4: contents added after the scan are judged at step 8; only changes made while that check
    ///   runs, before the move, remain. Open files, running apps and mounts are read live.
    /// - S2: a name that is not valid UTF-8 is decoded lossily (U+FFFD) and flagged by the reader
    ///   (`DirectoryEntry.nameIsExact`, #66). `TrashGuard` refuses a path holding U+FFFD; a directory
    ///   with such a name is never read through it (its path may lead to a sibling literally named
    ///   so), so it is `.unreadable` in the tree (unverified at step 8) and its folder is
    ///   `.containsUnverified`; a folder read is also checked to be the one listed (device and
    ///   inode). A descendant *file* with such a name is not judged by name, only moved along with
    ///   its folder.
    /// - Environment: the store judges against the environment it was last given; the app hands it
    ///   the apps running right before the move, in the same actor call (`trash(_:environment:…)`,
    ///   ruling R41), so only the window between that read and the move remains.
    /// Verdicts are dropped afterwards, since sizes and contents moved.
    ///
    /// `expectedVerdicts`: the verdict each item showed when the user confirmed it. The fresh one
    /// must equal it in full (level, reason and owner: the same level for another reason or app is
    /// not what the user agreed to). With a map, an item absent from it was never confirmed and is
    /// skipped `.verdictChanged` (fail closed); a nil map compares nothing. It has no default: a
    /// caller that confirms no verdicts says so with `nil`.
    ///
    /// Internal: the app always passes the live environment (`trash(_:environment:…)`, ruling R41);
    /// tests set one beforehand.
    func trash(_ ids: Set<NodeID>, actions: any DiskActions, packages: any PackageProbe,
               openFiles: @Sendable () -> OpenFileSet,
               expectedVerdicts: [NodeID: SafetyVerdict]?, keeping groups: [DuplicateGroup]? = nil) -> TrashOutcome {
        trash(ids, actions: actions, packages: packages, openFiles: openFiles, expectedVerdicts: expectedVerdicts,
              mountPoints: MountTable.current, keeping: groups)
    }

    /// `trash` judged against `environment`, which the store keeps from then on: set and used in
    /// this one actor call, so no environment handed over meanwhile (an update queued before it)
    /// can take its place between the two. The app passes the apps running right now (ruling R41).
    public func trash(_ ids: Set<NodeID>, environment: SafetyEnvironment, actions: any DiskActions,
                      packages: any PackageProbe, openFiles: @Sendable () -> OpenFileSet,
                      expectedVerdicts: [NodeID: SafetyVerdict]?,
                      keeping groups: [DuplicateGroup]? = nil) -> TrashOutcome {
        setEnvironment(environment)
        return trash(ids, actions: actions, packages: packages, openFiles: openFiles,
                     expectedVerdicts: expectedVerdicts, keeping: groups)
    }

    /// `trash` with the mount table injectable for tests: `mountPoints` returns every mount-on
    /// path, or nil when they cannot be read. `contentBudget` bounds step 8 for the whole call.
    /// `afterSlowChecks` (tests only) is called for each item that passed steps 1–8 and the
    /// duplicates guard, right before step 9: what changes on disk then must still be caught.
    func trash(_ ids: Set<NodeID>, actions: any DiskActions, packages: any PackageProbe,
               openFiles: @Sendable () -> OpenFileSet, expectedVerdicts: [NodeID: SafetyVerdict]?,
               mountPoints: () -> [String]?, contentBudget: Duration = .seconds(10),
               keeping groups: [DuplicateGroup]? = nil,
               attributes: (String) -> FileAttributes? = { SystemFileContentReader().attributes($0) },
               afterSlowChecks: (NodeID) -> Void = { _ in }) -> TrashOutcome {
        defer { verdictCache.removeAll() }
        let items = topMost(ids, keepingRemoved: true)
        var outcome = TrashOutcome()
        let check: TrashCheck
        switch trashGate(items, packages: packages, openFiles: openFiles, expectedVerdicts: expectedVerdicts,
                         mountPoints: mountPoints, contentBudget: contentBudget) {
        case .nothing:
            return outcome
        case let .all(reason):
            outcome.skipped = items.map { TrashOutcome.Skipped(node: $0, name: tree.name($0), reason: reason) }
            return outcome
        case let .ready(ready):
            check = ready
        }
        for id in items {
            let name = tree.name(id)
            if let reason = blocker(id, check)
                ?? groups.flatMap({ duplicateBlocker(id, groups: $0, gone: [], attributes: attributes) }) {
                outcome.skipped.append(TrashOutcome.Skipped(node: id, name: name, reason: reason))
                continue
            }
            afterSlowChecks(id)
            // 9. Last, right before the move, with nothing slow in between (#58): step 8 and the
            //    duplicates guard can take seconds, during which a folder above it may be swapped.
            let path = tree.path(of: id)
            let checked: OnDiskItem
            switch onDisk(id, devices: check.devices) {
            case let .blocked(reason):
                outcome.skipped.append(TrashOutcome.Skipped(node: id, name: name, reason: reason))
                continue
            case let .same(item):
                checked = item
            }
            do {
                // 10. The move.
                let trashed = try actions.moveToTrash(path)
                // 11. What went is what was checked: the system resolves the path again, and spends
                //     time (creating the volume's Trash folder) before its rename (#58).
                guard Self.movedItself(checked, name: name, trashedPath: trashed) else {
                    outcome.skipped.append(TrashOutcome.Skipped(node: id, name: name,
                                                                reason: .moveNotVerified(trashedPath: trashed)))
                    continue
                }
                let before = tree.size(FileTree.root)
                let counted = countedLinks(atOrBelow: id)
                tree.remove(id)
                reattribute(counted)
                dropVerdicts()
                let freed = before &- tree.size(FileTree.root)
                outcome.moved.append(TrashOutcome.Moved(node: id, name: name, size: freed, trashedPath: trashed))
            } catch {
                outcome.skipped.append(TrashOutcome.Skipped(node: id, name: name,
                                                            reason: .failed(error.localizedDescription)))
            }
        }
        return outcome
    }

    /// What `trash` would do with each `topMost` item of `ids`, without moving anything: the reason
    /// it would skip each one that may not go (absent: it would move). The same checks, in the same
    /// order (the call-level ones, then steps 1–8 and the duplicates guard), through the same code;
    /// steps 9 to 11 (step 7 again, the move, the check after it) are all it leaves out. It never
    /// changes the tree and judges against the environment the store has now (it sets none): what
    /// the rows on screen show. What it checks on disk for a tree from a saved scan is kept
    /// (`unverifiedListings`, `anchorTimes`, #61), so the move after it pays for none of it again.
    /// What it says holds for the moment it ran; `trash` checks everything again before each move.
    public func trashPreview(_ ids: Set<NodeID>, packages: any PackageProbe, openFiles: @Sendable () -> OpenFileSet,
                             expectedVerdicts: [NodeID: SafetyVerdict]?,
                             keeping groups: [DuplicateGroup]? = nil) -> [NodeID: TrashSkip] {
        trashPreview(ids, packages: packages, openFiles: openFiles, expectedVerdicts: expectedVerdicts,
                     mountPoints: MountTable.current, keeping: groups)
    }

    /// `trashPreview` with the mount table and content budget injectable for tests, as `trash`'s.
    func trashPreview(_ ids: Set<NodeID>, packages: any PackageProbe, openFiles: @Sendable () -> OpenFileSet,
                      expectedVerdicts: [NodeID: SafetyVerdict]?, mountPoints: () -> [String]?,
                      contentBudget: Duration = .seconds(10), keeping groups: [DuplicateGroup]? = nil,
                      attributes: (String) -> FileAttributes? = { SystemFileContentReader().attributes($0) })
        -> [NodeID: TrashSkip] {
        defer { verdictCache.removeAll() }
        let items = topMost(ids, keepingRemoved: true)
        switch trashGate(items, packages: packages, openFiles: openFiles, expectedVerdicts: expectedVerdicts,
                         mountPoints: mountPoints, contentBudget: contentBudget) {
        case .nothing:
            return [:]
        case let .all(reason):
            return Dictionary(uniqueKeysWithValues: items.map { ($0, reason) })
        case let .ready(check):
            var blocked: [NodeID: TrashSkip] = [:]
            // What `trash` would have moved by each item's turn, for the duplicates guard.
            var wouldMove: Set<NodeID> = []
            for id in items {
                if let reason = blocker(id, check)
                    ?? groups.flatMap({ duplicateBlocker(id, groups: $0, gone: wouldMove, attributes: attributes) }) {
                    blocked[id] = reason
                } else {
                    wouldMove.insert(id)
                }
            }
            return blocked
        }
    }

    /// What every item of one `trash` or `trashPreview` call is checked against, read once per call.
    struct TrashCheck {
        let open: OpenFileSet
        let packages: any PackageProbe
        let mounts: [String]
        let devices: Set<Int32>
        /// Step 8's history answer per folder item (one query per call).
        let changes: [NodeID: PathChanges]
        /// Step 8's budget for the whole call.
        let deadline: ContinuousClock.Instant
        let expectedVerdicts: [NodeID: SafetyVerdict]?
    }

    enum TrashGate {
        /// No item left (`topMost` dropped them all).
        case nothing
        /// Every item gets this reason: the scan has not finished, the open files or the mount
        /// table cannot be read.
        case all(TrashSkip)
        case ready(TrashCheck)
    }

    /// The checks that come before any item, and what the per-item ones need, read once (see
    /// `trash`): `openFiles` is called only when the scan has finished and there are items.
    private func trashGate(_ items: [NodeID], packages: any PackageProbe, openFiles: @Sendable () -> OpenFileSet,
                           expectedVerdicts: [NodeID: SafetyVerdict]?, mountPoints: () -> [String]?,
                           contentBudget: Duration) -> TrashGate {
        guard !items.isEmpty else { return .nothing }
        guard scanFinished else { return .all(.scanInProgress) }
        let open = openFiles()
        guard open.isComplete else { return .all(.cannotCheckOpenFiles) }
        guard let rawMounts = mountPoints() else { return .all(.containsUnverified) }
        let deadline = ContinuousClock.now + contentBudget
        return .ready(TrashCheck(open: open, packages: packages, mounts: MountTable.canonical(rawMounts),
                                 devices: allowedDevices(), changes: contentChanges(for: items), deadline: deadline,
                                 expectedVerdicts: expectedVerdicts))
    }

    /// The duplicates guard (#42), checked after steps 1–8 when `trash` moves copies a search found:
    /// `id` must be a copy of one of `groups`, still the version that was hashed, and another copy of
    /// its group must stay — not removed (nor in `gone`, what `trashPreview` would have moved by
    /// then), still its hashed version, and not foreign, at the search or now (#62: another user
    /// could remove or change it). Items go one by one, so the last copy never does.
    func duplicateBlocker(_ id: NodeID, groups: [DuplicateGroup], gone: Set<NodeID>,
                          attributes: (String) -> FileAttributes?) -> TrashSkip? {
        guard let group = groups.first(where: { $0.copies.contains { $0.node == id } }),
              let copy = group.copies.first(where: { $0.node == id }),
              let now = attributes(copy.path), now.isSameVersion(as: copy.record)
        else { return .changedSinceSearch }
        let anotherStays = group.copies.contains { other in
            other.node != id && !gone.contains(other.node) && !other.record.isForeign && contains(other.node)
                && !tree.flags(other.node).contains(.removed)
                && (attributes(other.path).map { $0.isSameVersion(as: other.record) && !$0.isForeign } ?? false)
        }
        return anotherStays ? nil : .lastCopy
    }

    /// Steps 1–8 of `trash` for one item: the first failing one, or nil when it may move.
    private func blocker(_ id: NodeID, _ check: TrashCheck) -> TrashSkip? {
        trashBlocker(id, open: check.open, packages: check.packages, mounts: check.mounts, devices: check.devices,
                     comparesVerdict: check.expectedVerdicts != nil, expectedVerdict: check.expectedVerdicts?[id],
                     deadline: check.deadline)
            // 8. Contents added since the scan (after step 7 proved it is the scanned object, which
            //    step 9 proves again after this walk).
            ?? (tree.kind(id) == .directory
                ? contentBlocker(id, path: tree.path(of: id), changes: check.changes[id], devices: check.devices,
                                 deadline: check.deadline)
                : nil)
    }

    /// The links carrying a hard-linked file's bytes (`countedLink`) at or below `id`, with their sizes.
    private func countedLinks(atOrBelow id: NodeID) -> [(id: NodeID, size: UInt64)] {
        guard !countedLink.isEmpty else { return [] }
        var found: [(id: NodeID, size: UInt64)] = []
        var stack = [id]
        while let n = stack.popLast() {
            if countedLink[n] != nil { found.append((n, tree.size(n))) }
            if tree.kind(n) == .directory { tree.forEachChild(of: n) { stack.append($0) } }
        }
        return found
    }

    /// After counted links left the tree: each file's bytes go to its lowest-ID link still in the
    /// tree, which becomes the counted one. A file with no link left is freed (nothing to do).
    private func reattribute(_ counted: [(id: NodeID, size: UInt64)]) {
        for (gone, size) in counted {
            guard let key = countedLink.removeValue(forKey: gone) else { continue }
            let remaining = hardLinks[key, default: []].filter { !tree.flags($0).contains(.removed) }
            if let heir = remaining.first {
                tree.credit(size, to: heir)
                countedLink[heir] = key
                hardLinks[key] = remaining
            } else {
                hardLinks[key] = nil
            }
        }
    }

    /// The devices items must still be on: those the scan was confined to, or, when none were
    /// recorded, the scan root's current device (stat once per `trash` call). Empty if neither is known.
    private func allowedDevices() -> Set<Int32> {
        if !scanDevices.isEmpty { return scanDevices }
        guard let root = try? DirectoryReader.stat(path: tree.path(of: FileTree.root)) else { return [] }
        return [root.device]
    }

    /// Checks 1–7 of `trash` for one item: the first failing one, or nil when it may move.
    private func trashBlocker(_ id: NodeID, open: OpenFileSet, packages: any PackageProbe,
                              mounts: [String], devices: Set<Int32>, comparesVerdict: Bool,
                              expectedVerdict: SafetyVerdict?, deadline: ContinuousClock.Instant) -> TrashSkip? {
        // 1. Already moved (`remove` marks the whole subtree).
        if tree.flags(id).contains(.removed) { return .missing }
        let path = tree.path(of: id)
        // 2. The independent guard; a mount point is never moved (it would take a volume along).
        if TrashGuard.refusal(path: path, home: environment.home) != nil { return .refused }
        if tree.flags(id).contains(.mountPoint) { return .refused }
        // 3. Fresh verdict, bypassing the cache; a leftover's age read on disk when a snapshot gave it.
        guard let verdict = leftoverVerdict(id, verdict: SafetyRules.evaluate(facts(id), in: environment),
                                            deadline: deadline) else { return .tooLargeToVerify }
        if verdict.level == .protected { return .protected(verdict.reason) }
        // Not what the user saw when confirming (an app launched or quit meanwhile, another reason or
        // owner at the same level), or never confirmed at all (no verdict for it).
        if comparesVerdict, verdict != expectedVerdict { return .verdictChanged }
        // 4. Inside a package LaunchServices knows of (registered types too).
        if Self.ancestorPaths(of: path).contains(where: packages.isPackage) { return .insidePackage }
        // 5. Open right now.
        let kind = tree.kind(id)
        if let use = open.use(of: path, isDirectory: kind == .directory) { return .openNow(use) }
        // 6. A volume mounted at or below it now (perhaps after the scan); something inside it
        //    that must never go, or contents never seen.
        if MountTable.hasMount(atOrBelow: path, in: mounts) { return .containsUnverified }
        if kind == .directory, let reason = subtreeBlocker(id, path: path) { return reason }
        // 7. On disk: the same object, reached through the same folders (again as step 9, last).
        return onDiskBlocker(id, devices: devices)
    }

    /// The item as steps 7 and 9 found it: its fresh entry, and the folder it was found in, verified
    /// and kept open (closed when this goes) so step 11 can look in it again after the move.
    final class OnDiskItem {
        let folder: Int32
        let entry: DirectoryEntry

        init(folder: Int32, entry: DirectoryEntry) {
            self.folder = folder
            self.entry = entry
        }

        deinit { close(folder) }
    }

    enum OnDisk {
        /// It is what the scan read, where the scan read it.
        case same(OnDiskItem)
        case blocked(TrashSkip)
    }

    /// Steps 7 and 9 of `trash` as a reason (nil: it is what the scan read).
    func onDiskBlocker(_ id: NodeID, devices: Set<Int32>) -> TrashSkip? {
        if case let .blocked(reason) = onDisk(id, devices: devices) { return reason }
        return nil
    }

    /// Steps 7 and 9 of `trash`: whether `id` is, on disk right now, the object the scan read,
    /// reached through the folders the scan read, each under the very name the tree holds. Walks
    /// down from the scan root by descriptor, one component at a time, following no link below the
    /// root: the root is opened by its path (links above it, such as `/tmp` or `/var`, are the
    /// system's and resolve as the move will resolve them; the root itself must not be one), then
    /// each folder is opened inside the previous one (`O_NOFOLLOW`) and must be a folder with the
    /// inode and device the scan recorded (where it recorded them: not for nodes filled by hand),
    /// whose name on disk is the tree's byte for byte. The firmlinks of the startup disk (`/Users`,
    /// `/private`…) are crossed as any lookup crosses them, and the scan recorded the folder they
    /// lead to (#46). The item itself is then examined inside its verified folder, not followed.
    ///
    /// Names are compared as bytes because APFS opens a look-alike as the real object: case
    /// (`projects`), Unicode folding (`\u{212A}eychains`, KELVIN SIGN, for `Keychains`;
    /// `photo\u{17F}library`, LONG S, for `photoslibrary`). A tree spelling a name otherwise than
    /// the disk (a forged snapshot, #61) would escape every rule keyed on names and paths. The name
    /// the file system reports for a hard-linked file can be another link's: then the folder is
    /// listed and must hold an entry of exactly that name, with the same inode.
    ///
    /// Gone (it or a folder above it) → `.missing`; a folder above it that is a link or no folder,
    /// or another folder, device or name than scanned → `.changed`; another error → `.failed`; the
    /// item another kind, object (inode) or name than scanned, now a mount point, or on a device
    /// outside `devices` → `.changed`.
    func onDisk(_ id: NodeID, devices: Set<Int32>) -> OnDisk {
        var folders: [NodeID] = []
        var cursor = tree.parent(id)
        while let folder = cursor {
            folders.append(folder)
            cursor = tree.parent(folder)
        }
        guard folders.last == FileTree.root else { return .blocked(.changed) }
        var descriptor: Int32 = -1
        for folder in folders.reversed() {
            let flags = O_SEARCH | O_NOFOLLOW | O_CLOEXEC
            let next = folder == FileTree.root
                ? open(tree.path(of: folder), flags)
                : openat(descriptor, tree.name(folder), flags)
            let failure = errno
            if descriptor >= 0 { close(descriptor) }
            descriptor = next
            guard next >= 0 else { return .blocked(Self.folderFailure(DirectoryReadError(errno: failure))) }
            guard let entry = try? DirectoryReader.stat(descriptor: descriptor), entry.kind == .directory,
                  Self.sameObject(entry, inode: tree.inode(folder)),
                  Self.sameDevice(entry, device: tree.device(ofDirectory: folder)),
                  // The root is opened by its path: its own name is not the tree's to check.
                  folder == FileTree.root || Self.sameName(entry, tree.name(folder))
            else {
                close(descriptor)
                return .blocked(.changed)
            }
        }
        // The item itself, inside its verified folder; the folder stays open only when it passes.
        let folder = descriptor
        func blocked(_ reason: TrashSkip) -> OnDisk {
            close(folder)
            return .blocked(reason)
        }
        let name = tree.name(id)
        let entry: DirectoryEntry
        do {
            entry = try DirectoryReader.stat(name: name, in: folder)
        } catch .notFound {
            return blocked(.missing)
        } catch {
            return blocked(.failed(Self.message(for: error)))
        }
        if let change = Self.onDiskChange(entry, kind: tree.kind(id), devices: devices) { return blocked(change) }
        guard Self.sameObject(entry, inode: tree.inode(id)),
              Self.sameName(entry, name) || Self.holdsLink(named: name, of: entry, in: folder)
        else { return blocked(.changed) }
        return .same(OnDiskItem(folder: folder, entry: entry))
    }

    /// Whether `entry`'s name on disk is `name`, byte for byte: read exactly (#66: a name that is not
    /// valid UTF-8 was decoded lossily and says nothing), and the same bytes (Swift's `==` would
    /// equate canonically equivalent spellings, such as KELVIN SIGN and `K`).
    static func sameName(_ entry: DirectoryEntry, _ name: String) -> Bool {
        entry.nameIsExact && entry.name.utf8.elementsEqual(name.utf8)
    }

    /// For a hard-linked file whose reported name is another link's: whether the folder open as
    /// `folder` lists an entry named exactly `name` with `entry`'s inode.
    private static func holdsLink(named name: String, of entry: DirectoryEntry, in folder: Int32) -> Bool {
        guard entry.kind == .file, entry.linkCount > 1 else { return false }
        let listed = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard listed >= 0 else { return false }
        defer { close(listed) }
        guard let listing = try? DirectoryReader.read(descriptor: listed) else { return false }
        return listing.entries.contains { sameName($0, name) && $0.inode == entry.inode }
    }

    /// Step 11 of `trash`: whether `moveToTrash` moved `item` itself. It must be gone from the
    /// folder it was checked in (still open), under `name`, and what the system names as its place
    /// in the Trash (`trashedPath`, nil when it named none) must be the same object (inode and
    /// device) as checked.
    private static func movedItself(_ item: OnDiskItem, name: String, trashedPath: String?) -> Bool {
        do {
            _ = try DirectoryReader.stat(name: name, in: item.folder)
            return false
        } catch .notFound {
        } catch {
            return false
        }
        guard let trashedPath, let there = try? DirectoryReader.stat(path: trashedPath) else { return false }
        return there.inode == item.entry.inode && there.device == item.entry.device
    }

    /// What a folder above an item that cannot be opened means: gone → `.missing`; a link or not a
    /// folder (`ELOOP`, `ENOTDIR`) → `.changed`; anything else, unreadable included → `.failed`.
    private static func folderFailure(_ error: DirectoryReadError) -> TrashSkip {
        switch error {
        case .notFound: .missing
        case .notADirectory, .other(ELOOP): .changed
        default: .failed(message(for: error))
        }
    }

    /// Whether a fresh look at a folder finds it on the device the scan recorded (0 = unknown, not
    /// compared).
    static func sameDevice(_ entry: DirectoryEntry, device: Int32) -> Bool { device == 0 || entry.device == device }

    /// `.changed` when a fresh `stat` of an item no longer matches the scan: another kind than
    /// `kind`, a mount point, or a device outside `devices` (an empty set matches nothing).
    static func onDiskChange(_ entry: DirectoryEntry, kind: NodeKind, devices: Set<Int32>) -> TrashSkip? {
        if entry.kind != kind || entry.isMountPoint || !devices.contains(entry.device) { return .changed }
        return nil
    }

    /// Whether a fresh `stat` names the object the scan read: the same inode, when one was recorded
    /// (0 = unknown, not compared).
    static func sameObject(_ entry: DirectoryEntry, inode: UInt64) -> Bool { inode == 0 || entry.inode == inode }

    /// Protected reasons that make a whole folder untrashable when a folder inside it has them.
    /// `.insidePackage` and `.notWritable` are absent: the package or folder goes along as a whole.
    static let subtreeBlockingReasons: Set<SafetyReason> = [
        .appleData, .photosLibrary, .runningApp, .runningAppData, .essentialFolder, .systemLocation, .trash,
        .unusualPath,
    ]

    /// Flags that mean a directory's contents were never (fully) seen. A folder read in part is
    /// in `unverifiedDirectories` too; its flag says so by itself, also in a tree whose list
    /// misses it (the two are saved apart).
    private static let unverifiedFlags: NodeFlags = [.mountPoint, .unreadable, .partlyRead]

    /// Why the folder `id` at `path` may not go because of what it holds, or nil:
    /// `.containsUnverified` when it or a folder below it (not removed) is a mount point, unreadable,
    /// read in part, or in `unverifiedDirectories` (dataless, not descended, not fully listed);
    /// `.containsProtected(reason)` for a folder below it whose fresh verdict is protected for one
    /// of `subtreeBlockingReasons`, or for a running app's bundle at or below it (compared as
    /// `SafetyPaths.folded`, by component).
    private func subtreeBlocker(_ id: NodeID, path: String) -> TrashSkip? {
        if !tree.flags(id).isDisjoint(with: Self.unverifiedFlags) || unverifiedDirectories.contains(id) {
            return .containsUnverified
        }
        var stack: [NodeID] = []
        tree.forEachChild(of: id) { stack.append($0) }
        while let n = stack.popLast() {
            guard tree.kind(n) == .directory, !tree.flags(n).contains(.removed) else { continue }
            if !tree.flags(n).isDisjoint(with: Self.unverifiedFlags) || unverifiedDirectories.contains(n) {
                return .containsUnverified
            }
            let verdict = SafetyRules.evaluate(facts(n), in: environment)
            if verdict.level == .protected, Self.subtreeBlockingReasons.contains(verdict.reason) {
                return .containsProtected(verdict.reason)
            }
            tree.forEachChild(of: n) { stack.append($0) }
        }
        let base = SafetyPaths.folded(path)
        let below = base + "/"
        for key in environment.running.pathKeys
        where key.utf8.elementsEqual(base.utf8) || key.utf8.starts(with: below.utf8) {
            return .containsProtected(.runningApp)
        }
        return nil
    }

    /// Every folder above `path`, nearest first, ending with `/` (split on `/` bytes, so names
    /// beginning with a combining mark cannot hide a separator).
    static func ancestorPaths(of path: String) -> [String] {
        let bytes = Array(path.utf8)
        var result: [String] = []
        var end = bytes.count
        while let slash = bytes[..<end].lastIndex(of: UInt8(ascii: "/")) {
            result.append(slash == 0 ? "/" : String(decoding: bytes[..<slash], as: UTF8.self))
            if slash == 0 { break }
            end = slash
        }
        return result
    }

    /// A readable, localized message for a failed `stat`.
    private static func message(for error: DirectoryReadError) -> String {
        let code: Int32
        switch error {
        case .permissionDenied: code = EACCES
        case .notFound: code = ENOENT
        case .nameTooLong: code = ENAMETOOLONG
        case .notADirectory: code = ENOTDIR
        case .other(let c): code = c
        case .replaced: code = ESTALE
        }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
    }
}
