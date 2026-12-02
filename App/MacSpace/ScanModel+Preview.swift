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

    /// "Archivio › Anteprima" (⌘Y): the previewable items of `previewTargets`.
    func previewSelection() {
        preview(previewTargets, clicked: nil)
    }

    /// What "Archivio › Anteprima" goes by, and is there for while not empty: the selection as the
    /// menus read it (`menuSelection`), so ⌘Y right after a ⌘-click counts the element clicked (#83).
    var previewTargets: [NodeID] { menuSelection.sorted() }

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
