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
        /// The chart's own context menu opened (`ChartMenu.isOwn`).
        case menuOpened
        /// A menu closed, this chart's or any other.
        case menuClosed
    }

    public func applying(_ event: Event) -> ChartMenuTarget {
        switch event {
        case let .hovered(target): target
        case .hoverEnded, .menuOpened, .menuClosed: self
        case let .chartChanged(shown):
            if case let .node(node, _, _) = self, !shown.contains(node) { .nothing } else { self }
        case .menuActed: .nothing
        }
    }
}

/// A chart's context menu (#47, #83): what it acts on (`ChartMenuTarget`) and whether it is open.
/// Opening it ends the hover and the hover's highlight with it, so while it is open the chart
/// keeps its target lit as a hovered element (`held`): what the menu acts on stays in sight.
public struct ChartMenu: Sendable, Equatable {
    /// What a right-click acts on.
    public private(set) var target: ChartMenuTarget = .nothing
    /// The chart's own menu is open, on `target`.
    public private(set) var isOpen = false

    public init() {}

    /// The element to show as hovered though the pointer is not over the chart: the open menu's
    /// target; `.nothing` while it is closed.
    public var held: ChartMenuTarget { isOpen ? target : .nothing }

    public mutating func apply(_ event: ChartMenuTarget.Event) {
        target = target.applying(event)
        switch event {
        case .menuOpened:
            // No target, no menu of the chart's: whatever opened is another one.
            isOpen = target != .nothing
        case .hoverEnded:
            break
        case .chartChanged:
            if target == .nothing { isOpen = false }
        case .hovered, .menuActed, .menuClosed:
            // The pointer is back over the chart (the hover shows what it is over from here on),
            // or the menu is gone.
            isOpen = false
        }
    }

    /// How far, in points, the pointer may be from where the chart last saw it and still count as
    /// not having moved.
    static let stillness = 1.0

    /// Whether a menu that starts now is the chart's own context menu. SwiftUI does not say when
    /// a `contextMenu` opens, only AppKit that some menu did: it is the chart's when a context
    /// click opened it (`contextClick`: the right button, or a control-click) with the pointer
    /// over the chart. That is while the chart is `hovering`; and, the hover having ended (the
    /// menu ends it, and so did one closed a moment ago), while the `pointer` still is where the
    /// chart last saw it over itself (`lastSeen`; nil: never), both in screen points.
    public static func isOwn(contextClick: Bool, hovering: Bool, pointer: (x: Double, y: Double),
                             lastSeen: (x: Double, y: Double)?) -> Bool {
        guard contextClick else { return false }
        if hovering { return true }
        guard let lastSeen else { return false }
        return abs(pointer.x - lastSeen.x) <= stillness && abs(pointer.y - lastSeen.y) <= stillness
    }
}
