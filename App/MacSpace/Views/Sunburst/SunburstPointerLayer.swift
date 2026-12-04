import MacSpaceCore
import SwiftUI

/// Pointer tracking, hit testing, clicks and the hover card. Hit tests use the arcs as drawn at
/// that moment, and are repeated after every chart update, so a still pointer never names a
/// segment that has moved away.
struct SunburstPointerLayer: View {
    let model: ScanModel
    let motion: SunburstMotion
    let motionGeneration: Int
    let geometry: ChartGeometry
    let canGoUp: Bool
    let total: UInt64
    let hover: ChartHover
    @State private var pointer: CGPoint?
    /// The segment this layer last hovered, so leaving the chart never clears a list hover.
    @State private var chartHoveredID: String?
    /// The context menu (#47): what a right-click acts on, and the element the open menu was
    /// opened on, lit until it closes (#83).
    @State private var menu = ChartMenu()

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) { tooltip }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location):
                    pointer = location
                    updateHover()
                case .ended:
                    pointer = nil
                    // The open menu's element stays lit, wherever the pointer went.
                    if updateMenu(.hoverEnded).showsHover { endHover() }
                }
            }
            .onTapGesture(coordinateSpace: .local) { location in
                click(at: location)
            }
            .contextMenu {
                ChartContextMenu(model: model, target: menu.target) { updateMenu(.menuActed) }
            }
            .background {
                // Says when a right-click is about to open the menu, and on what; when the menu
                // has opened; when it has closed. SwiftUI says none of these. It also holds a
                // click back until the menu above is built on the click's element.
                ChartMenuProbe(pointer: pointer, target: menu.target) { point in
                    // While work the user asked for is under way the chart takes no click.
                    guard !model.isWaiting else { return nil }
                    let element = menuTarget(target(at: point))
                    updateMenu(.contextClicked(on: element), pointerAt: point)
                    return element
                } opened: { element, point in
                    // The element the click was on: the chart may have moved under the pointer since.
                    updateMenu(.menuOpened(on: element), pointerAt: point)
                } closed: { point in
                    updateMenu(.menuClosed, pointerAt: point)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .pointerStyle(isOverTarget ? .link : nil)
            .task(id: motionGeneration) {
                // The arcs move under a still pointer: follow them while they settle.
                updateMenu(.chartChanged(shown: Set(model.segments.compactMap(\.node))))
                updateHover()
                try? await Task.sleep(for: .seconds(motion.duration + 0.02))
                if !Task.isCancelled { updateHover() }
            }
    }

    @ViewBuilder
    private var tooltip: some View {
        // No card while the menu is open: the lit element is the menu's, not the pointer's.
        if menu.showsHover, let pointer, let hovered = model.hovered {
            let size = geometry.size
            let node = hovered.node
            SegmentTooltip(subject: .init(segment: hovered, verdict: node.flatMap { model.verdicts[$0] },
                                          spotlightLastUsed: node.flatMap { model.spotlightLastUsed[$0] }),
                           total: total)
                .fixedSize()
                .alignmentGuide(.leading) { d in
                    pointer.x + 16 + d.width > size.width ? d.width + 10 - pointer.x : -(pointer.x + 16)
                }
                .alignmentGuide(.top) { d in
                    pointer.y + 20 + d.height > size.height ? d.height + 8 - pointer.y : -(pointer.y + 20)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .allowsHitTesting(false)
        }
    }

    private var isOverTarget: Bool {
        if hover.overCenter { return canGoUp }
        guard pointer != nil, let hovered = model.hovered else { return false }
        return hovered.node == nil || hovered.hasChildren
    }

    private enum Target: Equatable {
        case center
        case segment(ArcSegment)
        case none
    }

    private func target(at point: CGPoint) -> Target {
        let dx = point.x - geometry.center.x, dy = point.y - geometry.center.y
        let radius = (dx * dx + dy * dy).squareRoot()
        if radius < geometry.centerRadius { return .center }
        guard radius < geometry.radius else { return .none }
        let ring = (radius - geometry.centerRadius) / geometry.ringWidth + 1
        // atan2(x, -y): 0 at 12 o'clock, growing clockwise (y points down).
        let angle = atan2(Double(dx), Double(-dy))
        guard let segment = motion.hitTest(angle: angle, ring: ring, at: .now) else { return .none }
        return .segment(segment)
    }

    /// What a right-click on `target` acts on.
    private func menuTarget(_ target: Target) -> ChartMenuTarget {
        switch target {
        case .center: .center
        case let .segment(segment): segment.node.map {
            .node($0, hasChildren: segment.hasChildren,
                  preview: PreviewRules.availability(kind: segment.kind, flags: segment.flags))
        } ?? .nothing
        case .none: .nothing
        }
    }

    /// Hands `event` to the menu and returns the menu after it. While the menu is open the
    /// element it was opened on is lit as a hovered one (the hover layer draws it) and the hover
    /// shows nothing of its own. When the menu is gone, or a click came, the hover is shown anew
    /// at `place`: where the event knows the pointer to be on the chart (a click's place, the
    /// pointer's own when a menu closed). Nil, not on the chart or not known, shows nothing until
    /// the next hover event: the hover's own last place may be from before the menu (#83).
    @discardableResult
    private func updateMenu(_ event: ChartMenuTarget.Event, pointerAt place: CGPoint? = nil) -> ChartMenu {
        var next = menu
        let change = next.apply(event)
        if next != menu { menu = next }
        switch change {
        case .none:
            break
        case .lightHeld:
            switch next.held {
            case .center: show(.center)
            case let .node(node, _, _): show(model.segments.first { $0.node == node }.map(Target.segment) ?? .none)
            case .nothing: break
            }
        case .followPointer:
            if pointer != place { pointer = place }
            if let place { show(target(at: place)) } else { endHover() }
        }
        return next
    }

    /// Lights `target` as the hovered element of the chart.
    private func show(_ target: Target) {
        let overCenter = target == .center
        if hover.overCenter != overCenter { hover.overCenter = overCenter }
        let segment: ArcSegment? = if case let .segment(segment) = target { segment } else { nil }
        chartHoveredID = segment?.id
        if model.hovered != segment { model.hovered = segment }
    }

    /// Nothing of the chart is hovered any more, as far as this layer hovered it.
    private func endHover() {
        if hover.overCenter { hover.overCenter = false }
        if let id = model.hovered?.id, id == chartHoveredID { model.hovered = nil }
    }

    private func updateHover() {
        guard let pointer else { return }
        Perf.interval("updateHover") {
            let target = self.target(at: pointer)
            // Told to the menu also while it is open (it is what a right-click acts on once it
            // has closed), but then not shown: the light stays on the menu's element.
            if updateMenu(.hovered(menuTarget(target))).showsHover { show(target) }
        }
    }

    /// A click drills into a folder (the center goes up); a ⌘-click selects or deselects a segment.
    private func click(at point: CGPoint) {
        // A control-click opens the context menu only.
        if ChartSelection.isMenuClick { return }
        let target = target(at: point)
        if ChartSelection.isSelectClick {
            guard case let .segment(segment) = target else { return }
            ChartSelection.toggle(segment.node, in: model)
            return
        }
        switch target {
        case .center:
            if canGoUp { model.goUp() }
        case let .segment(segment):
            if let node = segment.node {
                if segment.hasChildren { model.drill(into: node) }
            } else {
                // "altri": its items, in the list (#55).
                model.showMerged(parent: segment.parent,
                                 drawnSiblings: model.segments.count { $0.parent == segment.parent && $0.node != nil })
            }
        case .none:
            break
        }
    }
}
