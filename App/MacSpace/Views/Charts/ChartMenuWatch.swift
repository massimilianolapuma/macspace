import AppKit
import MacSpaceCore
import SwiftUI

/// What a chart's pointer layer cannot learn from SwiftUI about its own context menu (#83): that
/// a right or control click is about to open it, and where; that it has opened; that it has closed.
/// An invisible view behind the layer, of the layer's size, which only watches: it takes no click
/// and no hover. What the three mean is decided by `ChartMenu`; this side only tells them.
///
/// - `clicked`: a context click on the chart reached the app, at this point of the layer; a click
///   made while a menu is open goes to that menu and is only told once the menu has closed and
///   the click is handed on. It answers the element the click is on, the one its menu must be
///   on (nil: the chart has no say on this click, which goes on as it is).
/// - `opened`: the chart's menu started, opened by a click on this element, at this point.
/// - `closed`: the chart's menu stopped, or another menu did while none of the chart's was
///   open, or a click that is no context click on the chart reached the app. With where the
///   pointer is on the layer then (the click's place, or the pointer's own when a menu stopped);
///   nil: not on it, or not known.
///
/// SwiftUI builds the menu from the layer as last drawn (`target`), not from what `clicked` has
/// just set: a click whose element the menu is not yet built on is held back until the layer
/// has drawn itself with it, then sent again (`ChartMenu.passage`); one on no element goes no
/// further.
struct ChartMenuProbe: NSViewRepresentable {
    /// The pointer's place in the layer as the hover gives it (nil: not over it), to check the
    /// probe's own reading of where a click falls against (`ChartMenu.geometryAgrees`).
    let pointer: CGPoint?
    /// What the layer's menu is on in this evaluation of the layer: what SwiftUI builds it on.
    let target: ChartMenuTarget
    let clicked: (CGPoint) -> ChartMenuTarget?
    let opened: (ChartMenuTarget, CGPoint) -> Void
    let closed: (CGPoint?) -> Void
    /// Where the pointer is in a window, in the window's coordinates; a test gives its own.
    var pointerInWindow: @MainActor (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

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
        watch.pointerInWindow = pointerInWindow
        watch.verify(against: pointer)
        watch.drawn(menuOn: target)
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
    var clicked: (CGPoint) -> ChartMenuTarget? = { _ in nil }
    var opened: (ChartMenuTarget, CGPoint) -> Void = { _, _ in }
    var closed: (CGPoint?) -> Void = { _ in }
    var pointerInWindow: @MainActor (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    private weak var view: NSView?
    private var observers: [any NSObjectProtocol] = []
    private var monitor: Any?
    /// The probe's reading of the pointer's place has agreed with the hover's once: it knows
    /// where a click falls on the layer. Until then it tells no click and no opening.
    private var verified = false
    /// What the layer's menu is built on, as the layer last drew itself.
    private var built: ChartMenuTarget = .nothing
    /// The last context click on the chart handed on or held back: the element and the place of
    /// the menu it opens. Nil once another click came or that menu has opened.
    private var click: (target: ChartMenuTarget, place: CGPoint)?
    /// A click held back until the menu is built on its element (`click`).
    private var held: NSEvent?
    /// A held click was sent again and has not come back to the monitor yet.
    private var sentAgain: NSEvent?
    /// The chart's own menu while it is tracked: only its end closes it.
    private var tracked: ObjectIdentifier?

    func start(on view: NSView) {
        guard observers.isEmpty, monitor == nil else { return }
        self.view = view
        let center = NotificationCenter.default
        // No queue: run where they are posted, the main thread, while the click that opened the
        // menu is still the app's current event.
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
                let menu = (note.object as? NSMenu).map(ObjectIdentifier.init)
                MainActor.assumeIsolated { self?.menuBegan(menu) }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] note in
                let menu = (note.object as? NSMenu).map(ObjectIdentifier.init)
                MainActor.assumeIsolated { self?.menuEnded(menu) }
            },
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // Local monitors run on the main thread. A click not handed on goes no further.
            let handedOn = MainActor.assumeIsolated { self?.mouseDown(event) ?? true }
            return handedOn ? event : nil
        }
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = nil
        sentAgain = nil
    }

    isolated deinit {
        stop()
    }

    /// Checks the probe's reading of the pointer's place against the hover's, until they agree once.
    func verify(against pointer: CGPoint?) {
        guard !verified, let pointer, let view, let window = view.window else { return }
        let worked = view.convert(pointerInWindow(window), from: nil)
        verified = ChartMenu.geometryAgrees((pointer.x, pointer.y), (worked.x, worked.y))
    }

    /// The layer drew itself with its menu on `target`. A click held back for that goes on now:
    /// through the app's queue, so it is the app's current event again when its menu opens, and
    /// after this update of the views has ended (the menu is rebuilt in it).
    func drawn(menuOn target: ChartMenuTarget) {
        built = target
        guard let event = held, click?.target == target else { return }
        held = nil
        sentAgain = event
        NSApp.postEvent(event, atStart: true)
    }

    /// A mouse-down the app is about to hand on; false: it must not be.
    private func mouseDown(_ event: NSEvent) -> Bool {
        if let again = sentAgain {
            sentAgain = nil
            // The held click, back: already told, and its menu is built on its element by now.
            if Self.isSame(event, as: again) { return true }
        }
        // A new click: one still held back is not sent after it, and no menu is open.
        held = nil
        click = nil
        tracked = nil
        guard let place = contextClickPlace(of: event) else {
            closed(self.place(of: event))
            return true
        }
        guard let target = clicked(place) else { return true }
        switch ChartMenu.passage(contextClickOn: target, menuBuiltOn: built) {
        case .handOn:
            click = (target, place)
            return true
        case .drop:
            return false
        case .hold:
            click = (target, place)
            held = event
            return false
        }
    }

    /// A menu started. The chart's own when the app's current event is a context click on the
    /// chart that this watch handed on: then it is on that click's element.
    private func menuBegan(_ menu: ObjectIdentifier?) {
        guard let event = NSApp.currentEvent, contextClickPlace(of: event) != nil, let click else { return }
        self.click = nil
        tracked = menu
        opened(click.target, click.place)
    }

    /// A menu stopped. While the chart's own is tracked, only its own end counts: another menu's
    /// end told late must not put out the element of the one open now.
    private func menuEnded(_ menu: ObjectIdentifier?) {
        if let tracked, let menu, menu != tracked { return }
        tracked = nil
        closed(pointerPlace())
    }

    /// Where on the layer `event` is, when it is a context click on it (`ChartMenu.isOwn`). Not
    /// while a sheet is up on the window: the chart takes no click then.
    private func contextClickPlace(of event: NSEvent) -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        let point = view.convert(event.locationInWindow, from: nil)
        let own = ChartMenu.isOwn(contextClick: Self.isContextClick(event),
                                  sameWindow: event.window === window && window.attachedSheet == nil,
                                  verified: verified, point: (point.x, point.y),
                                  size: (view.bounds.width, view.bounds.height))
        return own ? point : nil
    }

    /// Where on the layer `event` is; nil when it is not on it (`ChartMenu.isOnChart`).
    private func place(of event: NSEvent) -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        return onChart(view.convert(event.locationInWindow, from: nil), in: view, inItsWindow: event.window === window)
    }

    /// Where on the layer the pointer is now; nil when it is not on it, or another window is in
    /// front of the layer's there.
    private func pointerPlace() -> CGPoint? {
        guard let view, let window = view.window else { return nil }
        let front = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return onChart(view.convert(pointerInWindow(window), from: nil), in: view,
                       inItsWindow: front == window.windowNumber)
    }

    private func onChart(_ point: CGPoint, in view: NSView, inItsWindow: Bool) -> CGPoint? {
        let on = ChartMenu.isOnChart(inItsWindow: inItsWindow, verified: verified, point: (point.x, point.y),
                                     size: (view.bounds.width, view.bounds.height))
        return on ? point : nil
    }

    /// Whether `event` is `sent` come back from the app's queue: the queue hands back a copy, its
    /// time rounded.
    private static func isSame(_ event: NSEvent, as sent: NSEvent) -> Bool {
        event === sent || (event.type == sent.type && event.windowNumber == sent.windowNumber
            && event.locationInWindow == sent.locationInWindow && abs(event.timestamp - sent.timestamp) < 0.001)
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
