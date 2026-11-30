/// Why `ScanStore.trash` left an item where it was.
public enum TrashSkip: Sendable, Hashable {
    /// No longer on disk, or already moved to the Trash.
    case missing
    /// On disk it is no longer what was scanned: another kind of object (a folder now a symbolic
    /// link, a file now a folder), a folder above it replaced, now a mount point, or on another volume.
    case changed
    /// The safety rules, re-evaluated right before moving, protect it.
    case protected(SafetyReason)
    /// A folder holding something the rules protect as a whole (a running app, a Photos library,
    /// Apple data…), for the given reason; the folder itself may not be protected.
    case containsProtected(SafetyReason)
    /// Its fresh safety verdict (level, reason or owner) is not the one the user confirmed
    /// (`trash`'s `expectedVerdicts`), or it has no confirmed verdict there.
    case verdictChanged
    /// The app was still applying a new environment (apps index, apps launched or quit), so verdicts
    /// were not final and nothing was moved. `ScanStore.trash` never returns it; the app does.
    case appsAnalysisInProgress
    /// It, or a file inside it, is open in some process: who, as far as they could be named.
    case openNow(OpenUse)
    /// A folder above it is a package (per LaunchServices), so only the package as a whole may move.
    case insidePackage
    /// `TrashGuard` refused it.
    case refused
    /// The open files could not all be read (the process list, or a process of this user, could
    /// not be listed in full: `OpenFileSet.isComplete`), so nothing was moved.
    case cannotCheckOpenFiles
    /// A folder whose contents were not all seen (a mount point, an unreadable or dataless folder, a
    /// folder a cancelled scan did not finish listing, or one whose listing left an entry out), so
    /// what it holds cannot be checked.
    case containsUnverified
    /// Its contents could not all be checked on disk within the time a move may take (`trash`'s
    /// content budget): typically a big folder of a tree shown from a saved scan, whose listings are
    /// read from disk before anything inside them may go (#61). What was checked is remembered, so
    /// trying again gets further; a full scan ("Analisi completa") makes the check unnecessary.
    case tooLargeToVerify
    /// The scan is still running, so nothing was moved.
    case scanInProgress
    /// A duplicate copy (#42) that is no longer the version the search hashed, or no copy of any
    /// group given.
    case changedSinceSearch
    /// The last copy of its duplicates group still present and unchanged: it stays.
    case lastCopy
    /// Checking or moving it failed; the message says why.
    case failed(String)
    /// `moveToTrash` moved something, but not provably this item (#58): afterwards the item was
    /// still in the folder it was checked in, or what the system put in the Trash is another object
    /// (a folder above it swapped while the system prepared the move, or a network volume answering
    /// differently). Whatever went is at `trashedPath` in the Trash (nil when the system named no
    /// path), where the Finder can put it back. The scan's tree is left as it was.
    case moveNotVerified(trashedPath: String?)
}

/// What `ScanStore.trash` did with each top-most selected item.
public struct TrashOutcome: Sendable {
    public struct Moved: Sendable, Hashable {
        public var node: NodeID
        public var name: String
        /// What the tree's total dropped by when it was removed: its size, less the bytes of
        /// hard-linked files that passed to a link still in the tree (0 for a lone counted link).
        public var size: UInt64
        /// Where it is now inside the Trash; nil when the system reported no resulting path.
        public var trashedPath: String?

        public init(node: NodeID, name: String, size: UInt64, trashedPath: String?) {
            self.node = node
            self.name = name
            self.size = size
            self.trashedPath = trashedPath
        }
    }

    public struct Skipped: Sendable, Hashable {
        public var node: NodeID
        public var name: String
        public var reason: TrashSkip

        public init(node: NodeID, name: String, reason: TrashSkip) {
            self.node = node
            self.name = name
            self.reason = reason
        }
    }

    /// In the order they were moved (largest first).
    public var moved: [Moved]
    public var skipped: [Skipped]

    public init(moved: [Moved] = [], skipped: [Skipped] = []) {
        self.moved = moved
        self.skipped = skipped
    }
}
