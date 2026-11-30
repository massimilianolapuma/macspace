import Foundation

/// The rules of the item context menu and of "Mostra nel Finder" (#47): which items a menu acts
/// on, which paths a reveal shows, and the text "Copia percorso" puts on the pasteboard.
public enum ItemMenuRules {
    /// What a menu opened on `clicked` acts on: the whole selection, ascending, when `clicked` is
    /// itself selected and the selection holds more than one item; else `clicked` alone. An item
    /// that is only inside a selected folder is not selected itself, so it acts alone, as in the
    /// Finder.
    public static func targets(clicked: NodeID, selection: Set<NodeID>) -> [NodeID] {
        guard selection.count > 1, selection.contains(clicked) else { return [clicked] }
        return selection.sorted()
    }

    /// The paths a reveal shows, so it always lands somewhere: each path that still exists, else
    /// its nearest existing ancestor ("/" at worst; items moved or trashed since the scan, or a
    /// scan shown from a snapshot), each once, in first-seen order.
    public static func revealPaths(_ paths: [String], exists: (String) -> Bool) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for path in paths {
            var shown = path
            while shown != "/", !exists(shown) {
                shown = (shown as NSString).deletingLastPathComponent
                if shown.isEmpty { shown = "/" }
            }
            if seen.insert(shown).inserted { result.append(shown) }
        }
        return result
    }

    /// "Copia percorso": the paths as scanned, each once, sorted, one per line.
    public static func pasteboardText(_ paths: [String]) -> String {
        Set(paths).sorted().joined(separator: "\n")
    }
}
