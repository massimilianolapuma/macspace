import MacSpaceCore
import SwiftUI

/// The item context menus (#47). Nothing moves from a menu: "Sposta nel Cestino…" and "Rimuovi
/// solo la copia locale…" open the usual confirmation sheets.

/// "Mostra nel Finder" and "Copia percorso", counted when they act on several items.
struct FinderMenuItems: View {
    let count: Int
    let reveal: () -> Void
    let copy: () -> Void

    var body: some View {
        Button(action: reveal) {
            count == 1 ? Text("Mostra nel Finder") : Text("Mostra \(count) elementi nel Finder")
        }
        Button(action: copy) {
            count == 1 ? Text("Copia percorso") : Text("Copia \(count) percorsi")
        }
    }
}

/// "Anteprima" (#52): the Quick Look panel; disabled for a file only in the cloud (a preview could
/// download it), absent for folders and packages.
struct PreviewMenuItem: View {
    let availability: PreviewAvailability
    let open: () -> Void

    var body: some View {
        switch availability {
        case .available: Button("Anteprima", action: open)
        case .cloudOnly: Button("Anteprima (solo nel cloud)", action: open).disabled(true)
        case .hidden: EmptyView()
        }
    }
}

/// A chart's context menu for its target (`ChartMenuTarget`); nothing for merged elements and empty
/// space. `acted` runs after any of its items.
struct ChartContextMenu: View {
    let model: ScanModel
    let target: ChartMenuTarget
    let acted: () -> Void

    var body: some View {
        switch target {
        case .nothing: EmptyView()
        case .center: CenterContextMenu(model: model, acted: acted)
        case let .node(node, hasChildren, preview):
            NodeContextMenu(model: model, node: node, hasChildren: hasChildren, preview: preview, acted: acted)
        }
    }
}

/// The folder shown in the chart: only where it is, and its path.
struct CenterContextMenu: View {
    let model: ScanModel
    var acted: () -> Void = {}

    var body: some View {
        let center = model.center
        FinderMenuItems(count: 1) {
            model.revealInFinder([center])
            acted()
        } copy: {
            model.copyPaths([center])
            acted()
        }
    }
}

/// A chart element or a largest-items row. "Mostra nel Finder", "Copia percorso", "Sposta nel
/// Cestino…" and "Rimuovi solo la copia locale…" (#54, only where it can act) act on the selection
/// when `node` is selected with others; the rest on `node`. The selection is the one the menus
/// read (`ScanModel.menuSelection`): a ⌘-click a moment ago already counts.
struct NodeContextMenu: View {
    let model: ScanModel
    let node: NodeID
    let hasChildren: Bool
    /// Its "Anteprima"; with others selected, it previews theirs too, starting with `node`.
    let preview: PreviewAvailability
    var acted: () -> Void = {}

    var body: some View {
        let targets = model.menuTargets(for: node)
        FinderMenuItems(count: targets.count) {
            model.revealInFinder(targets)
            acted()
        } copy: {
            model.copyPaths(targets)
            acted()
        }
        Divider()
        PreviewMenuItem(availability: preview) {
            model.preview(targets, clicked: node)
            acted()
        }
        if targets.count == 1, hasChildren {
            Button("Apri") {
                model.drill(into: node)
                acted()
            }
        }
        // As the click will find it: with a ⌘-click a moment ago already counted (#83).
        let select = model.selectItem(for: node)
        Button {
            ChartSelection.toggle(node, in: model)
            acted()
        } label: {
            select.deselects ? Text("Deseleziona") : Text("Seleziona")
        }
        .disabled(!select.enabled)
        Divider()
        Button("Sposta nel Cestino…") {
            // Its scope is decided on the selection the store answers, not on `targets` (#83).
            model.requestTrash(menuOn: node)
            acted()
        }
        .disabled(model.trashUnavailableReason != nil
            || (targets.count == 1 && model.verdicts[node]?.level == .protected))
        if model.canRemoveLocalCopy(of: node) {
            Button("Rimuovi solo la copia locale…") {
                model.requestLocalCopy(targets)
                acted()
            }
            .disabled(model.trashUnavailableReason != nil)
        }
    }
}

/// A suggestion row: its item alone (ticks are not a selection). The iCloud section never offers
/// the Trash (#39), so its last item removes the local copy instead.
struct SuggestionRowMenu: View {
    let model: ScanModel
    let item: SuggestionItem
    let kind: SuggestionKind
    /// The section's items: "Anteprima"'s arrows move between those it can show.
    let section: [SuggestionItem]

    var body: some View {
        let ticked = model.isTicked(item)
        FinderMenuItems(count: 1) { model.revealInFinder(paths: [item.path]) } copy: { model.copyPaths(paths: [item.path]) }
        Divider()
        PreviewMenuItem(availability: item.preview) {
            model.preview(paths: section.filter { $0.preview == .available }.map(\.path), clicked: item.path)
        }
        Button("Mostra nel grafico") { model.reveal(item.id) }
        Button { model.setTicked(item, !ticked) } label: { ticked ? Text("Togli la spunta") : Text("Spunta") }
        Divider()
        if kind == .cloudCopies {
            Button("Rimuovi solo la copia locale…") { model.requestLocalCopy([item.id]) }
                .disabled(model.trashUnavailableReason != nil)
        } else {
            Button("Sposta nel Cestino…") { model.requestTrash([item.id]) }
                .disabled(model.trashUnavailableReason != nil)
        }
    }
}

/// A duplicate copy row: its copy alone. The Trash goes with its group, so the store keeps one
/// copy of it; the last unticked copy of the user's own cannot be ticked, nor go alone.
struct DuplicateRowMenu: View {
    let model: ScanModel
    let copy: DuplicateCopy
    let group: DuplicateGroup

    var body: some View {
        let ticked = model.isTicked(copy, in: group)
        FinderMenuItems(count: 1) { model.revealInFinder(paths: [copy.path]) } copy: { model.copyPaths(paths: [copy.path]) }
        Divider()
        // Copies are files on this Mac (the search skips cloud-only ones); the arrows move
        // between the group's copies.
        PreviewMenuItem(availability: .available) {
            model.preview(paths: group.copies.map(\.path), clicked: copy.path)
        }
        Button("Mostra nel grafico") { model.reveal(copy.node) }
        Button { model.setTicked(copy, in: group, !ticked) } label: { ticked ? Text("Togli la spunta") : Text("Spunta") }
            .disabled(!model.canToggle(copy, in: group))
        Divider()
        Button("Sposta nel Cestino…") { model.requestTrash([copy.node], keeping: [group]) }
            .disabled(model.trashUnavailableReason != nil || !group.mayTrashAlone(copy))
    }
}
