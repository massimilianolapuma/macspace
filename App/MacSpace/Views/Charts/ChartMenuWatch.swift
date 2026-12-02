import AppKit
import MacSpaceCore
import SwiftUI

/// What tells a chart's own context menu from every other menu (#83). SwiftUI's `contextMenu`
/// does not say when it opens; AppKit says when any menu starts and stops being tracked
/// (`onMenuTracking`). The chart's pointer layer hands those to its `ChartMenu`, and asks here
/// whether the menu starting is its own (`ChartMenu.isOwn`): the click that opened it, and where
/// the pointer was when the layer last saw it.
@MainActor
final class ChartMenuWatch {
    /// The pointer's place on screen when the chart last saw it over itself.
    private var lastSeen: CGPoint?

    /// The pointer is over the chart now.
    func pointerSeen() {
        lastSeen = NSEvent.mouseLocation
    }

    /// Whether the menu starting now is the chart's own; `hovering`: the pointer is over the chart.
    func isOwnMenu(hovering: Bool) -> Bool {
        let pointer = NSEvent.mouseLocation
        return ChartMenu.isOwn(contextClick: Self.isContextClick(NSApp.currentEvent), hovering: hovering,
                               pointer: (pointer.x, pointer.y), lastSeen: lastSeen.map { ($0.x, $0.y) })
    }

    /// Whether `event`, the latest the app took, is a click that opens a context menu: the right
    /// button, or a control-click (pressed, or already released by the time the menu starts).
    private static func isContextClick(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        return switch event.type {
        case .rightMouseDown, .rightMouseUp: true
        case .leftMouseDown, .leftMouseUp: event.modifierFlags.contains(.control)
        default: false
        }
    }
}

extension View {
    /// Calls `began` when a menu of the app starts being tracked (any menu: a context menu, the
    /// menu bar's, a pop-up button's), and `ended` when one stops.
    func onMenuTracking(began: @escaping () -> Void, ended: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in began() }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in ended() }
    }
}
