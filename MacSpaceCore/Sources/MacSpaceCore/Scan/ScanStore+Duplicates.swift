extension ScanStore {
    /// The files the duplicates search compares (#42), in tree order: regular files of at least
    /// `SafetyRules.duplicateMinSize`, not removed, not cloud-only, not a further hard link to a
    /// file already counted, not protected, and not below a dependency or build folder
    /// (`SafetyRules.duplicateSkippedFolders`). One per `(device, inode)`. Empty until the scan has
    /// finished, as a restored snapshot is not yet checked against the disk.
    public func duplicateCandidates() -> [DuplicateCandidate] {
        guard scanFinished else { return [] }
        struct Key: Hashable { let device: Int32; let inode: UInt64 }
        var seen = Set<Key>()
        var found: [DuplicateCandidate] = []
        // Directories still to walk, each with whether it lies inside a project.
        var pending: [(id: NodeID, inProject: Bool)] = [(FileTree.root, false)]
        while let (directory, above) = pending.popLast() {
            var files: [NodeID] = []
            var folders: [NodeID] = []
            var holdsGit = false
            tree.forEachChild(of: directory) { child in
                let flags = tree.flags(child)
                guard !flags.contains(.removed) else { return }
                let kind = tree.kind(child)
                // A repository's `.git` folder, or the `.git` file of a worktree or submodule.
                if tree.name(child) == ".git" { holdsGit = true }
                switch kind {
                case .directory:
                    if !SafetyRules.duplicateSkippedFolders.contains(tree.name(child)) { folders.append(child) }
                case .file:
                    if tree.size(child) >= SafetyRules.duplicateMinSize,
                       !flags.contains(.dataless), !flags.contains(.hardLinkDuplicate) {
                        files.append(child)
                    }
                default:
                    break
                }
            }
            let inProject = above || holdsGit
            let device = tree.device(ofDirectory: directory)
            for file in files {
                let level = judged(file).level
                guard level != .protected,
                      seen.insert(Key(device: device, inode: tree.inode(file))).inserted else { continue }
                found.append(DuplicateCandidate(node: file, path: tree.path(of: file), device: device,
                                                inode: tree.inode(file), level: level, inProject: inProject))
            }
            pending.append(contentsOf: folders.reversed().map { ($0, inProject) })
        }
        return found
    }

    /// The copies of `search` gone from the tree since (#80): moved to the Trash alone or inside a
    /// folder, so they leave their groups.
    public func goneCopies(of search: DuplicateSearch) -> Set<NodeID> {
        Set(search.groups.flatMap(\.copies).map(\.node).filter { !contains($0) || tree.flags($0).contains(.removed) })
    }
}
