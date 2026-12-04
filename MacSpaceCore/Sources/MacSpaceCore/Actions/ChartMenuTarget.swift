/// What a chart's context menu acts on (#47): what the pointer was last over, kept by the chart's
/// pointer layer. The hover may end as the menu opens, so the target outlives it; it is dropped
/// once it may no longer be what is under the pointer, so a right-click never acts on an item it
/// was not opened on (it opens no menu until the pointer moves again).
public enum ChartMenuTarget: Sendable, Equatable {
    case nothing
    /// The sunburst's center disc: the folder shown, whichever it is.
    case center
    /// An element; `preview` is whether its "Anteprima" is offered (#52).
    case node(NodeID, hasChildren: Bool, preview: PreviewAvailability)

    public enum Event: Sendable, Equatable {
        /// The pointer moved over `target` (`.nothing`: a merged element or empty space).
        case hovered(ChartMenuTarget)
        /// The pointer left the chart, as it may when the menu opens.
        case hoverEnded
        /// The chart now shows the elements `shown`.
        case chartChanged(shown: Set<NodeID>)
        /// A menu item ran: the pointer is where that item was, maybe over another element.
        case menuActed
        /// A right or control click on the chart reached the app, on the element `on` (#83). It
        /// comes before the menu it opens, and only while no menu is being tracked: the clicks
        /// made while one is open go to that menu. The menu SwiftUI has built by then may still
        /// be on another element (`ChartMenu.passage`).
        case contextClicked(on: ChartMenuTarget)
        /// The chart's own context menu opened (`ChartMenu.isOwn`), by a click on the element `on`.
        case menuOpened(on: ChartMenuTarget)
        /// No menu is open: one closed, this chart's or any other, or a click reached the app.
        case menuClosed
    }

    public func applying(_ event: Event) -> ChartMenuTarget {
        switch event {
        case let .hovered(target), let .contextClicked(target), let .menuOpened(target): target
        case .hoverEnded, .menuClosed: self
        case let .chartChanged(shown):
            if case let .node(node, _, _) = self, !shown.contains(node) { .nothing } else { self }
        case .menuActed: .nothing
        }
    }
}

/// A chart's context menu (#47, #83): what a right-click acts on, and the element the open menu
/// was opened on. While it is open the chart keeps that element lit as a hovered one (`held`), so
/// what the menu acts on stays in sight, and shows nothing else of the hover (`showsHover`): the
/// pointer passing over other elements moves neither the light nor the menu.
///
/// The click is what says which element a menu is on: the hover may be stale by then (no hover
/// event need reach the chart between a menu open on one element and a right-click on another).
public struct ChartMenu: Sendable, Equatable {
    /// What the pointer was last known to be over: by the hover, or by a click.
    private var pointed: ChartMenuTarget = .nothing
    /// The element the open menu was opened on; nil while no menu of the chart's is open.
    private var opened: ChartMenuTarget?

    public init() {}

    /// What the menu acts on: the element it was opened on while it is open, else what a
    /// right-click now would find under the pointer.
    public var target: ChartMenuTarget { opened ?? pointed }

    /// The chart's own menu is open.
    public var isOpen: Bool { opened != nil }

    /// The element to show as hovered whatever the pointer is over: the one the open menu was
    /// opened on; `.nothing` while it is closed.
    public var held: ChartMenuTarget { opened ?? .nothing }

    /// Whether the hover shows: its light on what the pointer is over, and its card. Not while the
    /// menu is open.
    public var showsHover: Bool { !isOpen }

    /// What an event asks of the chart's hover (its light and its card).
    public enum HoverChange: Sendable, Equatable {
        case none
        /// Light `held`, the element the menu has just opened on.
        case lightHeld
        /// Show the hover anew where the pointer really is, or nothing when that is not known or
        /// not on the chart. Never where the hover last said: no hover event reaches the chart
        /// while a menu is open, so its last reading may be from before the menu.
        case followPointer
    }

    /// What becomes of a right or control click on the chart.
    public enum ClickPassage: Sendable, Equatable {
        /// Handed on now: the menu it opens is already built on its element.
        case handOn
        /// Not handed on: it opens no menu.
        case drop
        /// Held back until the chart has drawn itself with the menu on its element, then handed on.
        case hold
    }

    /// What becomes of a right or control click on `element`, when the chart's menu was last
    /// built on `built`.
    ///
    /// Not handed on when on no element (empty space, a merged element, a gap): there is no menu
    /// there, and SwiftUI opens an empty one when the menu it last built for the chart had items.
    ///
    /// Held back when the menu is built on another element: SwiftUI builds a context menu from
    /// the views as last drawn, not from what the click has just set. Handed on at once, the
    /// click would light its element and open the menu of the one before (a menu open on a file,
    /// a right-click on a folder: the folder lit, the file's menu acting on the file).
    public static func passage(contextClickOn element: ChartMenuTarget, menuBuiltOn built: ChartMenuTarget) -> ClickPassage {
        if element == .nothing { return .drop }
        return element == built ? .handOn : .hold
    }

    /// Takes `event`; returns what it asks of the hover.
    @discardableResult
    public mutating func apply(_ event: ChartMenuTarget.Event) -> HoverChange {
        let before = held
        change(event)
        if held != before { return held == .nothing ? .followPointer : .lightHeld }
        // A click says where the pointer is, whatever the hover last said.
        if case .contextClicked = event { return .followPointer }
        return .none
    }

    private mutating func change(_ event: ChartMenuTarget.Event) {
        // Followed also while the menu is open: it is what a right-click acts on once it closes.
        pointed = pointed.applying(event)
        switch event {
        case .hovered, .hoverEnded:
            break
        case let .menuOpened(element):
            // On no element there is no menu of the chart's to hold anything for.
            opened = element == .nothing ? nil : element
        case .chartChanged:
            // Its element left the chart: nothing to light, nothing to act on.
            if let element = opened, element.applying(event) == .nothing {
                opened = nil
                pointed = .nothing
            }
        case .contextClicked, .menuActed, .menuClosed:
            // A click that reaches the app finds no menu open; an action or a close ends it.
            opened = nil
        }
    }

    /// Whether a menu that starts now is the chart's own context menu, and whether a click is one
    /// on the chart. SwiftUI does not say when a `contextMenu` opens, only AppKit that some menu
    /// did: it is the chart's when the click that opened it is a context click (`contextClick`:
    /// the right button, or a control-click) in the chart's own window (`sameWindow`), at a
    /// `point` of the chart (in its own coordinates, `size` its size). And only once the chart
    /// knows where a click falls on it (`verified`, `geometryAgrees`): else it claims nothing.
    public static func isOwn(contextClick: Bool, sameWindow: Bool, verified: Bool, point: (x: Double, y: Double),
                             size: (width: Double, height: Double)) -> Bool {
        contextClick && isOnChart(inItsWindow: sameWindow, verified: verified, point: point, size: size)
    }

    /// Whether a click, or the pointer, at `point` is on the chart: in the chart's own window
    /// (`inItsWindow`; for the pointer, with that window the front one there), within its `size`,
    /// once the chart knows where a place of the window falls on it (`verified`). When a menu
    /// closes, this is how the chart learns where the pointer really is.
    public static func isOnChart(inItsWindow: Bool, verified: Bool, point: (x: Double, y: Double),
                                 size: (width: Double, height: Double)) -> Bool {
        inItsWindow && verified
            && point.x >= 0 && point.y >= 0 && point.x <= size.width && point.y <= size.height
    }

    /// How far apart, in points, two readings of the same pointer at rest may be.
    static let pointerSlack = 1.5

    /// Whether the pointer's place as the hover gives it and as worked out the way a click's
    /// place is (`isOwn`'s `point`) are the same place. Once they are, the chart knows where a
    /// click falls on it; while the pointer moves the two readings differ, which proves nothing.
    public static func geometryAgrees(_ hover: (x: Double, y: Double), _ worked: (x: Double, y: Double)) -> Bool {
        abs(hover.x - worked.x) <= pointerSlack && abs(hover.y - worked.y) <= pointerSlack
    }
}
