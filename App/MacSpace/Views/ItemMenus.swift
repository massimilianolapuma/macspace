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
        case let .node(node, hasChildren, _):
            NodeContextMenu(model: model, node: node, hasChildren: hasChildren, acted: acted)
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

/// A chart element or a largest-items row. "Mostra nel Finder", "Copia percorso" and "Sposta nel
/// Cestino…" act on the selection when `node` is selected with others; the rest on `node`.
struct NodeContextMenu: View {
    let model: ScanModel
    let node: NodeID
    let hasChildren: Bool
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
        if targets.count == 1, hasChildren {
            Button("Apri") {
                model.drill(into: node)
                acted()
            }
        }
        Button {
            ChartSelection.toggle(node, in: model)
            acted()
        } label: {
            model.selection.contains(node) ? Text("Deseleziona") : Text("Seleziona")
        }
        .disabled(!model.isSelectable(node) || model.isInsideSelection(node))
        Divider()
        Button("Sposta nel Cestino…") {
            if targets.count == 1 { model.requestTrash([node]) } else { model.requestTrashOfSelection() }
            acted()
        }
        .disabled(model.trashUnavailableReason != nil
            || (targets.count == 1 && model.verdicts[node]?.level == .protected))
    }
}

/// A suggestion row: its item alone (ticks are not a selection). The iCloud section never offers
/// the Trash (#39), so its last item removes the local copy instead.
struct SuggestionRowMenu: View {
    let model: ScanModel
    let item: SuggestionItem
    let kind: SuggestionKind

    var body: some View {
        let ticked = model.isTicked(item)
        FinderMenuItems(count: 1) { model.revealInFinder(paths: [item.path]) } copy: { model.copyPaths(paths: [item.path]) }
        Divider()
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
/// copy of it; the last unticked copy cannot be ticked.
struct DuplicateRowMenu: View {
    let model: ScanModel
    let copy: DuplicateCopy
    let group: DuplicateGroup

    var body: some View {
        let ticked = model.isTicked(copy, in: group)
        FinderMenuItems(count: 1) { model.revealInFinder(paths: [copy.path]) } copy: { model.copyPaths(paths: [copy.path]) }
        Divider()
        Button("Mostra nel grafico") { model.reveal(copy.node) }
        Button { model.setTicked(copy, in: group, !ticked) } label: { ticked ? Text("Togli la spunta") : Text("Spunta") }
            .disabled(!model.canToggle(copy, in: group))
        Divider()
        Button("Sposta nel Cestino…") { model.requestTrash([copy.node], keeping: [group]) }
            .disabled(model.trashUnavailableReason != nil)
    }
}
