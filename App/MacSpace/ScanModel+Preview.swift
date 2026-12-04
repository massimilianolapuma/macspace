import AppKit
import MacSpaceCore

/// "Anteprima" (#52): the standard Quick Look panel, driven by `previewShown` and `previewItems`
/// (`ContentView`'s `quickLookPreview`). The rules are `PreviewRules`; this side looks up paths
/// and checks the disk.
extension ScanModel {
    /// Previews the previewable items among `ids` (no folders, packages or cloud-only files),
    /// showing `clicked`, or the first when nil. Beeps when nothing can be shown.
    func preview(_ ids: [NodeID], clicked: NodeID?) {
        guard let store, !ids.isEmpty else { return }
        let request = previewRequests.begin()
        Task {
            var paths: [String] = []
            var clickedPath: String?
            for id in ids {
                guard let row = await store.row(id),
                      PreviewRules.availability(kind: row.kind, flags: row.flags) == .available,
                      let path = await store.path(of: id) else { continue }
                paths.append(path)
                if id == clicked { clickedPath = path }
            }
            guard store === self.store, previewRequests.isCurrent(request) else { return }
            // The clicked item itself cannot be previewed: show nothing rather than another item.
            if clicked != nil, clickedPath == nil { return NSSound.beep() }
            await open(paths: paths, clicked: clickedPath, request: request)
        }
    }

    /// Previews `paths`, already known previewable (suggestion, duplicate and Trash rows), showing
    /// `clicked`.
    func preview(paths: [String], clicked: String) {
        let request = previewRequests.begin()
        Task { await open(paths: paths, clicked: clicked, request: request) }
    }

    // What a row or a chart element previews. Its context menu and its VoiceOver action both call
    // these, so both hand the panel the same files (#84).

    /// "Anteprima" on a chart element or a largest-items row: the selection when `node` is in it
    /// with others (`menuTargets`), showing `node`; else `node` alone.
    func preview(node: NodeID) {
        preview(menuTargets(for: node), clicked: node)
    }

    /// "Anteprima" on a suggestion row: the files of its section that can be previewed, showing
    /// `item`'s.
    func preview(_ item: SuggestionItem, in section: [SuggestionItem]) {
        preview(paths: section.filter { $0.preview == .available }.map(\.path), clicked: item.path)
    }

    /// "Anteprima" on a duplicate copy row: the copies of its group (files on this Mac: the
    /// search skips cloud-only ones), showing `copy`.
    func preview(_ copy: DuplicateCopy, in group: DuplicateGroup) {
        preview(paths: group.copies.map(\.path), clicked: copy.path)
    }

    /// "Archivio › Anteprima" (⌘Y): the previewable items of `previewTargets`.
    func previewSelection() {
        preview(previewTargets, clicked: nil)
    }

    /// What "Archivio › Anteprima" goes by, and is there for while not empty: the selection as the
    /// menus read it (`menuSelection`), so ⌘Y right after a ⌘-click counts the element clicked (#83).
    var previewTargets: [NodeID] { menuSelection.sorted() }

    /// After a move to the Trash (#84): an open panel goes on without the files that went, `moved`
    /// in `store` and whatever was below them, as `PreviewRules.panelItems(shown:items:afterMoving:)`
    /// says: it never shows a file now in the Trash and keeps the user's place (the next file when
    /// the one it showed went, closed when none is left).
    ///
    /// The panel's state is read once, after the paths are looked up. Not covered: what that rule
    /// does not match (a path spelled another way, a link to a moved file), and an "Anteprima"
    /// still checking the disk when the move ends, which opens on what it found there.
    func dropFromPreview(_ moved: [NodeID], in store: ScanStore) async {
        guard previewShown != nil, !moved.isEmpty else { return }
        var paths: [String] = []
        for id in moved {
            if let path = await store.path(of: id) { paths.append(path) }
        }
        // Read now, in one go: the panel's arrows may have moved it meanwhile.
        guard let shown = previewShown else { return }
        func path(_ url: URL) -> String { url.path(percentEncoded: false) }
        guard let next = PreviewRules.panelItems(shown: path(shown), items: previewItems.map(path), afterMoving: paths)
        else {
            previewShown = nil
            return
        }
        guard next.items.count != previewItems.count else { return }
        let left = Set(next.items)
        // The items first: the file shown must be among them when the panel looks it up.
        previewItems = previewItems.filter { left.contains(path($0)) }
        if next.shown != path(shown) { previewShown = previewItems.first { path($0) == next.shown } }
    }

    /// Opens the panel on the files of `paths` still on this Mac (not gone, not evicted to the cloud
    /// since the scan), or beeps when the clicked one is not or none is left; nothing when a newer
    /// request started meanwhile.
    private func open(paths: [String], clicked: String?, request: Int) async {
        let items = await Self.onDisk(paths, clicked: clicked)
        guard previewRequests.isCurrent(request) else { return }
        guard let items else { return NSSound.beep() }
        previewItems = items.items.map { URL(filePath: $0) }
        previewShown = URL(filePath: items.shown)
    }

    @concurrent nonisolated private static func onDisk(_ paths: [String],
                                                       clicked: String?) async -> (shown: String, items: [String])? {
        PreviewRules.panelItems(clicked: clicked, candidates: paths, exists: PreviewRules.isPreviewableOnDisk)
    }
}
