import AppKit
import MacSpaceCore

/// "Mostra nel Finder" and "Copia percorso" (#47): the item context menus and "Archivio › Mostra
/// nel Finder". The rules are `ItemMenuRules`; this side looks up paths and calls AppKit.
extension ScanModel {
    /// What a context menu opened on `node` acts on: the selection when `node` is in it with others,
    /// else `node` alone.
    func menuTargets(for node: NodeID) -> [NodeID] {
        ItemMenuRules.targets(clicked: node, selection: menuSelection)
    }

    /// The selection as the menus read it: with the changes still on their way to the store, so a
    /// right-click right after a ⌘-click acts on the selection with the element clicked (#83).
    var menuSelection: Set<NodeID> { selectionOnItsWay ?? selection }

    /// Shows `ids` in the Finder, together. Items the store no longer holds are skipped; nothing
    /// happens if the scan was replaced meanwhile.
    func revealInFinder(_ ids: [NodeID]) {
        withPaths(of: ids) { [weak self] in self?.revealInFinder(paths: $0) }
    }

    /// Shows `paths` in the Finder; a path no longer on disk shows its nearest existing folder.
    func revealInFinder(paths: [String]) {
        let shown = ItemMenuRules.revealPaths(paths) { FileManager.default.fileExists(atPath: $0) }
        guard !shown.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(shown.map { URL(fileSystemPath: $0) })
    }

    /// Puts the paths of `ids` on the pasteboard, one per line.
    func copyPaths(_ ids: [NodeID]) {
        withPaths(of: ids) { [weak self] in self?.copyPaths(paths: $0) }
    }

    /// Puts `paths`, as scanned, on the pasteboard as plain text, one per line.
    func copyPaths(paths: [String]) {
        guard !paths.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(ItemMenuRules.pasteboardText(paths), forType: .string)
    }

    /// "Archivio › Mostra nel Finder": the selection, or the folder shown when nothing is selected.
    func revealSelectionOrCenter() {
        revealInFinder(selectionOrCenter)
    }

    /// What "Archivio › Mostra nel Finder" shows: the selection as the menus read it
    /// (`menuSelection`), or the folder shown.
    var selectionOrCenter: [NodeID] {
        let selection = menuSelection
        return selection.isEmpty ? [center] : selection.sorted()
    }

    /// Looks up the paths of `ids` in the current store, then hands over those it still holds,
    /// unless the store was replaced meanwhile.
    private func withPaths(of ids: [NodeID], _ use: @escaping @MainActor ([String]) -> Void) {
        guard let store, !ids.isEmpty else { return }
        Task {
            var paths: [String] = []
            for id in ids {
                if let path = await store.path(of: id) { paths.append(path) }
            }
            guard store === self.store, !paths.isEmpty else { return }
            use(paths)
        }
    }
}
