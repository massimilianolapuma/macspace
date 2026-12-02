import Darwin

/// Whether an item's "Anteprima" (Quick Look, #52) is offered.
public enum PreviewAvailability: Sendable, Equatable {
    /// Offered.
    case available
    /// Shown disabled: the file is only in the cloud, and a preview could download it.
    case cloudOnly
    /// Not shown: a folder or a package (Quick Look shows only an icon), or an item moved to the
    /// Trash since the scan.
    case hidden
}

/// The rules of "Anteprima" (#52): which items it is offered for, and what the Quick Look panel
/// opens with.
public enum PreviewRules {
    /// Whether "Anteprima" is offered for an item of `kind` with `flags`.
    public static func availability(kind: NodeKind, flags: NodeFlags) -> PreviewAvailability {
        if flags.contains(.removed) || kind == .directory { return .hidden }
        return flags.contains(.dataless) ? .cloudOnly : .available
    }

    /// What the panel opens with: `candidates` still on disk (`exists`), each once, in their order,
    /// showing `clicked` (or, with none, the first). Nil when the clicked item is gone or nothing is
    /// left, so nothing opens on an item that was not asked for.
    public static func panelItems<T: Hashable>(clicked: T?, candidates: [T],
                                                exists: (T) -> Bool) -> (shown: T, items: [T])? {
        var seen = Set<T>()
        let items = candidates.filter { seen.insert($0).inserted && exists($0) }
        if let clicked {
            return items.contains(clicked) ? (clicked, items) : nil
        }
        return items.first.map { ($0, items) }
    }

    /// What a panel open on `items`, showing `shown`, goes on with once the paths `moved` went to
    /// the Trash (#84). Two aims: never show a file that is now in the Trash, and keep the user's
    /// place. So: the items neither at nor below a moved path, in their order; still showing
    /// `shown` unless it went itself, and then the item that followed it, or with none after it
    /// the one before. Nil when nothing is left: the panel closes.
    ///
    /// Paths are matched as spelled, folder by folder. Not matched, and so left in the panel: a
    /// path spelled another way than the moved one (another letter case, a symlinked or firmlinked
    /// folder above it), and a symbolic link whose target, not the link itself, was moved.
    public static func panelItems(shown: String, items: [String],
                                  afterMoving moved: [String]) -> (shown: String, items: [String])? {
        let gone = Set(moved.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        // Each folder above `path` is looked up, so a neighbour whose name starts alike stays.
        func went(_ path: String) -> Bool {
            var current = Substring(path)
            while !gone.contains(String(current)) {
                guard let slash = current.lastIndex(of: "/") else { return false }
                guard slash != current.startIndex else { return current.count > 1 && gone.contains("/") }
                current = current[..<slash]
            }
            return true
        }
        let stays = items.map { !went($0) }
        let left = zip(items, stays).filter(\.1).map(\.0)
        guard !left.isEmpty else { return nil }
        // By the rule, not by whether the list names it: a file that did not go stays on show.
        if !went(shown) { return (shown, left) }
        let at = items.firstIndex(of: shown) ?? items.startIndex
        let next = items.indices[at...].first { stays[$0] } ?? items.indices[..<at].last { stays[$0] }
        return next.map { (items[$0], left) }
    }

    /// Whether `path` is, right now, a regular file whose contents are on this Mac (following
    /// symlinks): checked when the panel opens, since the scan's flags can be stale (a file evicted
    /// to the cloud since, a link to a folder). `stat` reads metadata only, so it never downloads.
    public static func isPreviewableOnDisk(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(SF_DATALESS) == 0
    }
}

/// The latest of several overlapping requests: an older one that finishes late is dropped, so it
/// never replaces, or reopens, what a newer one showed.
public struct LatestRequest: Sendable {
    private var current = 0

    public init() {}

    /// Starts a request and returns its token; every earlier token stops being current.
    public mutating func begin() -> Int {
        current += 1
        return current
    }

    public func isCurrent(_ token: Int) -> Bool { token == current }
}
