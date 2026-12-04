import MacSpaceCore
import SwiftUI

/// Pointer tracking, hit testing, clicks and the hover card. Hit tests use the tiles as drawn at
/// that moment (inset rects, so the gaps hover nothing), and are repeated after every map
/// update, so a still pointer never names a tile that has moved away.
struct TreemapPointerLayer: View {
    let model: ScanModel
    let motion: TreemapMotion
    let motionGeneration: Int
    let canvas: TreemapCanvas
    let total: UInt64
    @State private var pointer: CGPoint?
    /// The tile this layer last hovered, so leaving the map never clears a list hover.
    @State private var mapHoveredID: String?
    /// The context menu (#47): what a right-click acts on, and the tile the open menu was opened
    /// on, lit until it closes (#83).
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
                    // The open menu's tile stays lit, wherever the pointer went.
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
                    let element = menuTarget(motion.hitTest(point, canvas: canvas, at: .now))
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
                // The tiles move under a still pointer: follow them while they settle.
                updateMenu(.chartChanged(shown: Set(model.tiles.compactMap(\.node))))
                updateHover()
                try? await Task.sleep(for: .seconds(max(motion.endsAt.timeIntervalSinceNow, 0) + 0.02))
                if !Task.isCancelled { updateHover() }
            }
    }

    @ViewBuilder
    private var tooltip: some View {
        // No card while the menu is open: the lit tile is the menu's, not the pointer's.
        if menu.showsHover, let pointer, let hovered = model.hoveredTile {
            let size = canvas.size
            let node = hovered.node
            SegmentTooltip(subject: .init(tile: hovered, verdict: node.flatMap { model.verdicts[$0] },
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
        guard pointer != nil, let hovered = model.hoveredTile else { return false }
        return hovered.node == nil || hovered.hasChildren
    }

    /// What a right-click on `tile` acts on (nil: no tile there).
    private func menuTarget(_ tile: TreemapTile?) -> ChartMenuTarget {
        tile.flatMap { tile in tile.node.map {
            .node($0, hasChildren: tile.hasChildren,
                  preview: PreviewRules.availability(kind: tile.kind, flags: tile.flags))
        } }
            ?? .nothing
    }

    /// Hands `event` to the menu and returns the menu after it. While the menu is open the tile
    /// it was opened on is lit as a hovered one (the hover layer draws it) and the hover shows
    /// nothing of its own. When the menu is gone, or a click came, the hover is shown anew at
    /// `place`: where the event knows the pointer to be on the map (a click's place, the pointer's
    /// own when a menu closed). Nil, not on the map or not known, shows nothing until the next
    /// hover event: the hover's own last place may be from before the menu (#83).
    @discardableResult
    private func updateMenu(_ event: ChartMenuTarget.Event, pointerAt place: CGPoint? = nil) -> ChartMenu {
        var next = menu
        let change = next.apply(event)
        if next != menu { menu = next }
        switch change {
        case .none:
            break
        case .lightHeld:
            // The map has no center: only a tile is ever held.
            if case let .node(node, _, _) = next.held { show(model.tiles.first { $0.node == node }) }
        case .followPointer:
            if pointer != place { pointer = place }
            if let place { show(motion.hitTest(place, canvas: canvas, at: .now)) } else { endHover() }
        }
        return next
    }

    /// Lights `tile` as the hovered tile of the map (nil: none).
    private func show(_ tile: TreemapTile?) {
        mapHoveredID = tile?.id
        if model.hoveredTile != tile { model.hoveredTile = tile }
    }

    /// No tile is hovered any more, as far as this layer hovered it.
    private func endHover() {
        if let id = model.hoveredTile?.id, id == mapHoveredID { model.hoveredTile = nil }
    }

    private func updateHover() {
        guard let pointer else { return }
        Perf.interval("treemap updateHover") {
            let tile = motion.hitTest(pointer, canvas: canvas, at: .now)
            // Told to the menu also while it is open (it is what a right-click acts on once it
            // has closed), but then not shown: the light stays on the menu's tile.
            if updateMenu(.hovered(menuTarget(tile))).showsHover { show(tile) }
        }
    }

    /// A tile with children drills into it; on a section that includes its header. A ⌘-click
    /// selects or deselects the tile instead.
    private func click(at point: CGPoint) {
        // A control-click opens the context menu only.
        if ChartSelection.isMenuClick { return }
        guard let tile = motion.hitTest(point, canvas: canvas, at: .now) else { return }
        if ChartSelection.isSelectClick {
            ChartSelection.toggle(tile.node, in: model)
            return
        }
        guard let node = tile.node else {
            // "altri": its items, in the list (#55).
            model.showMerged(parent: tile.parent,
                             drawnSiblings: model.tiles.count { $0.parent == tile.parent && $0.node != nil })
            return
        }
        guard tile.hasChildren else { return }
        model.drill(into: node)
    }
}
