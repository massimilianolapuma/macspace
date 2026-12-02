import AppKit
import MacSpaceCore
import SwiftUI

/// What a chart's pointer layer cannot learn from SwiftUI about its own context menu (#83): that
/// a right or control click is about to open it, and where; that it has opened; that it has closed.
/// An invisible view behind the layer, of the layer's size, which only watches: it takes no click
/// and no hover. What the three mean is decided by `ChartMenu`; this side only tells them.
///
/// - `clicked`: a context click on the chart reached the app, at this point of the layer. Told
///   before the click is handed on, so before SwiftUI builds the menu; a click made while a menu
///   is open goes to that menu and is only told once the menu has closed and the click is handed on.
/// - `opened`: a menu started, opened by a context click at this point of the layer.
/// - `closed`: a menu stopped, or a click that is no context click on the chart reached the app.
struct ChartMenuProbe: NSViewRepresentable {
    /// The pointer's place in the layer as the hover gives it (nil: not over it), to check the
    /// probe's own reading of where a click falls against (`ChartMenu.geometryAgrees`).
    let pointer: CGPoint?
    let clicked: (CGPoint) -> Void
    let opened: (CGPoint) -> Void
    let closed: () -> Void

    func makeCoordinator() -> ChartMenuWatch { ChartMenuWatch() }

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        context.coordinator.start(on: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        // The layer's handlers of this evaluation: they read its current chart.
        let watch = context.coordinator
        watch.clicked = clicked
        watch.opened = opened
        watch.closed = closed
        watch.verify(against: pointer)
    }

    static func dismantleNSView(_ view: NSView, coordinator: ChartMenuWatch) {
        coordinator.stop()
    }

    /// The layer's coordinates (origin at the top left), and never the target of an event.
    private final class ProbeView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The probe's observers, one set for the layer's life: AppKit's menu tracking notifications (a
/// menu of the app started or stopped being tracked: any menu) and the mouse-down events the app
/// hands on. AppKit hands on none of the clicks made while a menu is open (the menu takes them),
/// so a mouse-down seen here also means no menu is open.
@MainActor
final class ChartMenuWatch {
    var clicked: (CGPoint) -> Void = { _ in }
    var opened: (CGPoint) -> Void = { _ in }
    var closed: () -> Void = {}

    private weak var view: NSView?
    private var observers: [any NSObjectProtocol] = []
    private var monitor: Any?
    /// The probe's reading of the pointer's place has agreed with the hover's once: it knows
    /// where a click falls on the layer. Until then it tells no click and no opening.
    private var verified = false

    func start(on view: NSView) {
        guard observers.isEmpty, monitor == nil else { return }
        self.view = view
        let center = NotificationCenter.default
        // No queue: run where they are posted, the main thread, while the click that opened the
        // menu is still the app's current event.
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuBegan() }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed() }
            },
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // Local monitors run on the main thread.
            MainActor.assumeIsolated { self?.mouseDown(event) }
            return event
        }
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit {
        stop()
    }

    /// Checks the probe's reading of the pointer's place against the hover's, until they agree once.
    func verify(against pointer: CGPoint?) {
        guard !verified, let pointer, let view, let window = view.window else { return }
        let worked = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        verified = ChartMenu.geometryAgrees((pointer.x, pointer.y), (worked.x, worked.y))
    }

    private func mouseDown(_ event: NSEvent) {
        if let point = ownPoint(of: event) { clicked(point) } else { closed() }
    }

    private func menuBegan() {
        guard let event = NSApp.currentEvent, let point = ownPoint(of: event) else { return }
        opened(point)
    }

    /// Where on the layer `event` is, when it is a context click on it (`ChartMenu.isOwn`).
    private func ownPoint(of event: NSEvent) -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        let point = view.convert(event.locationInWindow, from: nil)
        let own = ChartMenu.isOwn(contextClick: Self.isContextClick(event), sameWindow: event.window === window,
                                  verified: verified, point: (point.x, point.y),
                                  size: (view.bounds.width, view.bounds.height))
        return own ? point : nil
    }

    /// Whether `event` is a click that opens a context menu: the right button, or a control-click
    /// (pressed, or already released by the time the menu starts).
    private static func isContextClick(_ event: NSEvent) -> Bool {
        switch event.type {
        case .rightMouseDown, .rightMouseUp: true
        case .leftMouseDown, .leftMouseUp: event.modifierFlags.contains(.control)
        default: false
        }
    }
}
