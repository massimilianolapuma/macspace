/// What a chart's context menu acts on (#47): what the pointer was last over, kept by the chart's
/// pointer layer. Opening the menu ends the hover, so the target outlives it; it is dropped once it
/// may no longer be what is under the pointer, so a right-click never acts on an item it was not
/// opened on (it opens no menu until the pointer moves again).
public enum ChartMenuTarget: Sendable, Equatable {
    case nothing
    /// The sunburst's center disc: the folder shown, whichever it is.
    case center
    /// An element; `preview` is whether its "Anteprima" is offered (#52).
    case node(NodeID, hasChildren: Bool, preview: PreviewAvailability)

    public enum Event: Sendable, Equatable {
        /// The pointer moved over `target` (`.nothing`: a merged element or empty space).
        case hovered(ChartMenuTarget)
        /// The pointer left the chart, as it does when the menu opens.
        case hoverEnded
        /// The chart now shows the elements `shown`.
        case chartChanged(shown: Set<NodeID>)
        /// A menu item ran: the pointer is where that item was, maybe over another element.
        case menuActed
    }

    public func applying(_ event: Event) -> ChartMenuTarget {
        switch event {
        case let .hovered(target): target
        case .hoverEnded: self
        case let .chartChanged(shown):
            if case let .node(node, _, _) = self, !shown.contains(node) { .nothing } else { self }
        case .menuActed: .nothing
        }
    }
}
