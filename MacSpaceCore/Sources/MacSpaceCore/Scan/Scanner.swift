import Foundation

public struct ScanProgress: Sendable {
    public var filesSeen: Int
    /// Bytes added to the tree by the reads completed so far (hard-link duplicates excluded).
    /// The final report equals the store's `rootSize`; earlier ones can trail it slightly.
    public var bytesSeen: UInt64
    /// Directories queued or being read.
    public var directoriesPending: Int

    public init(filesSeen: Int, bytesSeen: UInt64, directoriesPending: Int) {
        self.filesSeen = filesSeen
        self.bytesSeen = bytesSeen
        self.directoriesPending = directoriesPending
    }
}

public struct ScanSummary: Sendable {
    /// Non-directory entries (files, symbolic links, other).
    public var files: Int
    /// Directory entries found below the root.
    public var directories: Int
    /// Directories that could not be read.
    public var unreadable: Int
    /// Directories read only in part: the file system left an entry out (`DirectoryListing.isComplete`
    /// false), the tree had no room for its entries (#65), or it was full before the folder's turn
    /// came, so it was never read (#85). Each is marked `NodeFlags.partlyRead`. A read cut short
    /// by cancellation does not count, nor does a folder a cancelled scan never started; the
    /// folders still queued when the tree fills do, in a cancelled scan too: no scan would have
    /// read them.
    public var partlyRead: Int
    public var totalSize: UInt64
    public var duration: Duration
    /// The scan's task was cancelled before its reads drained: the tree may be incomplete (#92).
    public var wasCancelled: Bool
}

/// A folder the scanner is about to list, as its parent's listing named it (the root: as `stat`
/// gave it, zeros when it could not be read).
public struct DirectoryRequest: Sendable, Equatable {
    public var path: String
    public var device: Int32
    public var inode: UInt64

    public init(path: String, device: Int32, inode: UInt64) {
        self.path = path
        self.device = device
        self.inode = inode
    }
}

/// Lists one folder for the scanner: `DirectoryReader.read`, a refresh's saved listings
/// (`SavedScan.listingReader`), or a stand-in in tests.
public typealias ListingReader = @Sendable (DirectoryRequest) throws(DirectoryReadError) -> DirectoryListing

/// Walks a directory tree in parallel and fills a `ScanStore`.
/// At most `maxConcurrency` directory reads are in flight; each read directory costs one
/// actor hop (`insert`, or `markUnreadable` when the read fails).
public struct Scanner: Sendable {
    public let rootPath: String
    public let boundary: ScanBoundary
    public let maxConcurrency: Int
    /// Lists one directory.
    let reader: ListingReader

    static let progressInterval: Duration = .milliseconds(100)

    /// One read per active core, minus two: the cooperative pool keeps threads free for
    /// UI-facing work (store queries, the main actor's tasks) while a scan saturates the rest.
    public static var defaultConcurrency: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
    }

    /// The reader of `init(rootPath:boundary:maxConcurrency:)`: each folder read is checked to be the
    /// one its parent's listing named (`DirectoryReader.read(_:)`, #66).
    public static let defaultReader: ListingReader = { request throws(DirectoryReadError) in
        try DirectoryReader.read(request)
    }

    public init(rootPath: String, boundary: ScanBoundary, maxConcurrency: Int = Scanner.defaultConcurrency) {
        self.init(rootPath: rootPath, boundary: boundary, maxConcurrency: maxConcurrency, listing: Scanner.defaultReader)
    }

    /// With `reader` in place of `DirectoryReader.read`, so tests can return incomplete listings.
    init(rootPath: String, boundary: ScanBoundary, maxConcurrency: Int = Scanner.defaultConcurrency,
         reader: @escaping @Sendable (String) throws(DirectoryReadError) -> DirectoryListing) {
        self.init(rootPath: rootPath, boundary: boundary, maxConcurrency: maxConcurrency,
                  listing: { request throws(DirectoryReadError) in try reader(request.path) })
    }

    /// With `listing` reading each folder, told which folder the scan expects there (a refresh
    /// reads saved listings where nothing changed).
    public init(rootPath: String, boundary: ScanBoundary, maxConcurrency: Int = Scanner.defaultConcurrency,
                listing: @escaping ListingReader) {
        self.rootPath = rootPath
        self.boundary = boundary
        self.maxConcurrency = max(1, maxConcurrency)
        reader = listing
    }

    /// Scans from `rootPath` into `store`, whose root node represents `rootPath`.
    /// On cancellation, reads already in flight are drained and the summary reports
    /// `wasCancelled`; the store keeps whatever was inserted. `progress` is called at most every
    /// `progressInterval`, plus once with the final counts when the scan ends.
    ///
    /// Directory reads (and their `ScanStore` inserts) run in child tasks at `.utility`
    /// priority, whatever the caller's priority, so higher-priority work, such as UI queries
    /// to the same store, is scheduled ahead of them. Together with the default limit
    /// (`defaultConcurrency`), this keeps store queries responsive while a scan is running.
    public func scan(into store: ScanStore,
                     progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> ScanSummary {
        await scan(into: store, baseline: store.history.baseline(devices: boundary.allowedDevices), progress: progress)
    }

    /// `scan(into:progress:)`, with the history's position taken by the caller beforehand: a
    /// refresh takes it before asking the history what changed (`SavedScan.refreshStart`), so no
    /// change can fall between the two (one in both is only read twice).
    public func scan(into store: ScanStore, baseline: ChangeBaseline?,
                     progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> ScanSummary {
        let clock = ContinuousClock()
        let start = clock.now
        var lastReport = start
        // The root's identity, before the first read: `trash` checks the root is still this folder.
        // The history's position too, so changes made while the scan runs count as changes.
        let rootEntry = try? DirectoryReader.stat(path: rootPath)
        var pending: [(id: NodeID, request: DirectoryRequest)] = [
            (id: FileTree.root, request: DirectoryRequest(path: rootPath, device: rootEntry?.device ?? 0,
                                                          inode: rootEntry?.inode ?? 0)),
        ]
        var inFlight = 0
        var files = 0, directories = 0, unreadable = 0, partlyRead = 0
        var bytes: UInt64 = 0
        var cancelled = false
        /// The tree has no room left (`ScanStore.Inserted.treeIsFull`): no more folders are read.
        var treeIsFull = false
        /// Directories whose listing is missing (never read, the scan was cancelled) or partial
        /// (an entry was left out, or the read was cut short by cancellation).
        var unverified: [NodeID] = []
        /// Directories listed from a saved scan, not from disk (`DirectoryListing.isFromSnapshot`).
        var fromSnapshot: [NodeID] = []
        let boundary = self.boundary
        let reader = self.reader
        await store.markScanStarted(rootInode: rootEntry?.inode ?? 0, rootDevice: rootEntry?.device ?? 0,
                                    baseline: baseline)

        await withTaskGroup(of: DirectoryResult.self) { group in
            while true {
                while !cancelled, inFlight < maxConcurrency, !pending.isEmpty {
                    if Task.isCancelled {
                        cancelled = true
                        break
                    }
                    let next = pending.removeLast()
                    group.addTask(priority: .utility) {
                        await Self.process(next.id, request: next.request, store: store, boundary: boundary,
                                           reader: reader)
                    }
                    inFlight += 1
                }
                guard let result = await group.next() else { break }
                inFlight -= 1
                switch result {
                case .skipped(let id):
                    cancelled = true
                    unverified.append(id)
                case .unreadable:
                    unreadable += 1
                case let .read(id, children, fileCount, directoryCount, byteCount, partial, incomplete, skipped,
                               saved, full):
                    if partial { unverified.append(id) }
                    unreadable += skipped
                    if saved { fromSnapshot.append(id) }
                    if incomplete { partlyRead += 1 }
                    if full { treeIsFull = true }
                    pending.append(contentsOf: children)
                    files += fileCount
                    directories += directoryCount
                    bytes &+= byteCount
                }
                // Nothing read from here on would fit: the queued folders are not read to be
                // discarded, they count as read in part as they are (#85). Reads already in flight
                // end on their own, and what they queue stops here too.
                if treeIsFull, !pending.isEmpty {
                    partlyRead += pending.count
                    await store.markLeftUnread(pending.map(\.id))
                    pending.removeAll()
                }
                if let progress, clock.now - lastReport >= Self.progressInterval {
                    lastReport = clock.now
                    progress(ScanProgress(filesSeen: files, bytesSeen: bytes,
                                          directoriesPending: pending.count + inFlight))
                }
            }
        }
        // The loop sees a cancellation only while it has folders left to start: one that lands
        // during the last reads cuts them short (their folders are unverified) with nothing left
        // to start, and the scan must not then pass for complete (#92).
        if Task.isCancelled { cancelled = true }
        unverified += pending.map(\.id)
        await store.markScanFinished(allowedDevices: boundary.allowedDevices, unverifiedDirectories: unverified,
                                     savedListings: fromSnapshot)
        progress?(ScanProgress(filesSeen: files, bytesSeen: bytes, directoriesPending: 0))

        return ScanSummary(files: files, directories: directories, unreadable: unreadable, partlyRead: partlyRead,
                           totalSize: await store.rootSize(), duration: clock.now - start,
                           wasCancelled: cancelled)
    }

    private enum DirectoryResult: Sendable {
        /// `partial`: the listing is incomplete (`DirectoryListing.isComplete`: an entry the file
        /// system reported an error for, or a malformed record, was left out) or was cut short by
        /// cancellation, so the directory's contents are not all known (`unverifiedDirectories`).
        /// `incomplete`: the file system left an entry out (not cancellation), or the tree had no room
        /// for the entries (`ScanStore.Inserted.isComplete`), counted in `partlyRead`; `bytes` are
        /// then its direct files' (#85).
        /// `unreadable`: subfolders added unreadable without a read (`ScanStore.Inserted.unreadable`).
        /// `saved`: the listing came from a saved scan (`DirectoryListing.isFromSnapshot`).
        /// `full`: the tree is full after this folder (`ScanStore.Inserted.treeIsFull`).
        case read(id: NodeID, children: [(id: NodeID, request: DirectoryRequest)], files: Int, directories: Int,
                  bytes: UInt64,
                  partial: Bool, incomplete: Bool, unreadable: Int, saved: Bool, full: Bool)
        case unreadable
        case skipped(NodeID)
    }

    /// Reads one directory and inserts its entries: one actor hop either way.
    private static func process(_ id: NodeID, request: DirectoryRequest, store: ScanStore, boundary: ScanBoundary,
                                reader: ListingReader) async -> DirectoryResult {
        let path = request.path
        guard !Task.isCancelled else { return .skipped(id) }
        let listing: DirectoryListing
        do {
            listing = try reader(request)
        } catch {
            await store.markUnreadable(id)
            return .unreadable
        }
        let entries = listing.entries
        var files = 0, directories = 0
        for entry in entries {
            if entry.kind == .directory { directories += 1 } else { files += 1 }
        }
        // `read` stops early without throwing once the task is cancelled (the listing then says
        // incomplete too); checked again here in case cancellation came right after it.
        // `read` also stops early (incomplete) once cancelled: only an incomplete listing of a task
        // still running is the file system's doing.
        let cancelled = Task.isCancelled
        let incomplete = !listing.isComplete && !cancelled
        let inserted = await store.insert(entries, under: id, parentPath: path, boundary: boundary,
                                          listedInPart: incomplete)
        // Left out because the tree has no room (#65): read in part, none of its entries counted,
        // only its direct files' bytes (#85).
        guard inserted.isComplete else {
            return .read(id: id, children: [], files: 0, directories: 0, bytes: inserted.bytes, partial: true,
                         incomplete: true, unreadable: 0, saved: listing.isFromSnapshot, full: inserted.treeIsFull)
        }
        let partial = !listing.isComplete || cancelled
        let children = inserted.descend.map {
            (id: $0.id, request: DirectoryRequest(path: $0.path, device: $0.device, inode: $0.inode))
        }
        return .read(id: id, children: children, files: files, directories: directories,
                     bytes: inserted.bytes, partial: partial, incomplete: incomplete, unreadable: inserted.unreadable,
                     saved: listing.isFromSnapshot, full: inserted.treeIsFull)
    }
}
