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
