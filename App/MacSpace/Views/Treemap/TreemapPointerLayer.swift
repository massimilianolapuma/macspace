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
    /// The context menu (#47): what a right-click acts on (the last hover target, kept when the
    /// hover ends), and whether it is open (#83).
    @State private var menu = ChartMenu()
    /// Tells this map's menu from the others when one opens.
    @State private var menuWatch = ChartMenuWatch()

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) { tooltip }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location):
                    pointer = location
                    menuWatch.pointerSeen()
                    updateHover()
                case .ended:
                    pointer = nil
                    updateMenu(.hoverEnded)
                    // The open menu's tile stays lit: opening the menu is what ended the hover.
                    if !menu.isOpen { endHover() }
                }
            }
            .onTapGesture(coordinateSpace: .local) { location in
                click(at: location)
            }
            .contextMenu {
                ChartContextMenu(model: model, target: menu.target) { updateMenu(.menuActed) }
            }
            .onMenuTracking {
                if menuWatch.isOwnMenu(hovering: pointer != nil) { updateMenu(.menuOpened) }
            } ended: {
                updateMenu(.menuClosed)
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
        if let pointer, let hovered = model.hoveredTile {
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

    /// Hands `event` to the menu. While the menu is open its target is lit as a hovered tile (the
    /// hover layer draws it; no hover card, the pointer is on the menu), and let go when the menu
    /// closes with the pointer still away from the map (#83).
    private func updateMenu(_ event: ChartMenuTarget.Event) {
        let wasOpen = menu.isOpen
        var next = menu
        next.apply(event)
        if next != menu { menu = next }
        if next.isOpen, !wasOpen {
            if case let .node(node, _, _) = next.held, let tile = model.tiles.first(where: { $0.node == node }) {
                mapHoveredID = tile.id
                if model.hoveredTile != tile { model.hoveredTile = tile }
            }
        } else if wasOpen, !next.isOpen, pointer == nil {
            endHover()
        }
    }

    /// No tile is hovered any more, as far as this layer hovered it.
    private func endHover() {
        if let id = model.hoveredTile?.id, id == mapHoveredID { model.hoveredTile = nil }
    }

    private func updateHover() {
        guard let pointer else { return }
        Perf.interval("treemap updateHover") {
            let tile = motion.hitTest(pointer, canvas: canvas, at: .now)
            mapHoveredID = tile?.id
            let menuTarget: ChartMenuTarget = tile.flatMap { tile in tile.node.map {
                .node($0, hasChildren: tile.hasChildren,
                      preview: PreviewRules.availability(kind: tile.kind, flags: tile.flags))
            } }
                ?? .nothing
            updateMenu(.hovered(menuTarget))
            if model.hoveredTile != tile { model.hoveredTile = tile }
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
