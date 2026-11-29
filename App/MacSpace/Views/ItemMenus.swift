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

/// What the pointer was over when a chart's context menu opened. Kept by the pointer layer and not
/// cleared when the hover ends, which it does as the menu opens.
enum ChartMenuTarget: Equatable {
    case nothing
    /// The sunburst's center disc: the folder shown.
    case center
    case node(NodeID, hasChildren: Bool)
}

/// A chart's context menu for its target; nothing for merged elements and empty space.
struct ChartContextMenu: View {
    let model: ScanModel
    let target: ChartMenuTarget

    var body: some View {
        switch target {
        case .nothing: EmptyView()
        case .center: CenterContextMenu(model: model)
        case let .node(node, hasChildren): NodeContextMenu(model: model, node: node, hasChildren: hasChildren)
        }
    }
}

/// The folder shown in the chart: only where it is, and its path.
struct CenterContextMenu: View {
    let model: ScanModel

    var body: some View {
        let center = model.center
        FinderMenuItems(count: 1) { model.revealInFinder([center]) } copy: { model.copyPaths([center]) }
    }
}

/// A chart element or a largest-items row. "Mostra nel Finder", "Copia percorso" and "Sposta nel
/// Cestino…" act on the selection when `node` is selected with others; the rest on `node`.
struct NodeContextMenu: View {
    let model: ScanModel
    let node: NodeID
    let hasChildren: Bool

    var body: some View {
        let targets = model.menuTargets(for: node)
        FinderMenuItems(count: targets.count) { model.revealInFinder(targets) } copy: { model.copyPaths(targets) }
        Divider()
        if targets.count == 1, hasChildren {
            Button("Apri") { model.drill(into: node) }
        }
        Button { ChartSelection.toggle(node, in: model) } label: {
            model.selection.contains(node) ? Text("Deseleziona") : Text("Seleziona")
        }
        .disabled(!model.isSelectable(node) || model.isInsideSelection(node))
        Divider()
        Button("Sposta nel Cestino…") {
            if targets.count == 1 { model.requestTrash([node]) } else { model.requestTrashOfSelection() }
        }
        .disabled(model.trashUnavailableReason != nil
            || (targets.count == 1 && model.verdicts[node]?.level == .protected))
    }
}
