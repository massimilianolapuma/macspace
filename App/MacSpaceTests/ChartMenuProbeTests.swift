import AppKit
import MacSpaceCore
import Observation
import SwiftUI
import Testing
@testable import MacSpace

/// `ChartMenuProbe` with a context menu as the charts' pointer layers have it (#83): the menu a
/// right-click opens is the one of the element clicked, also when the layer last drew the menu
/// of another.
///
/// SwiftUI builds a context menu from the views as last drawn. A click that sets the element as
/// it arrives, handed on at once, opened the menu of the element before: these tests fail on
/// that. A real window, off screen, takes right-clicks made here (no pointer is moved); the
/// hosting view records each menu SwiftUI builds for a click and shows none.
@Suite(.serialized) @MainActor
struct ChartMenuProbeTests {
    private static let file = ChartMenuTarget.node(4, hasChildren: false, preview: .available)
    private static let folder = ChartMenuTarget.node(9, hasChildren: true, preview: .hidden)

    @Test func aClickOnTheElementTheMenuIsBuiltOnOpensItAtOnce() async throws {
        let chart = try await Chart.ready(drawnOn: Self.file)
        defer { chart.close() }
        chart.rightClick(on: Self.file)
        #expect(chart.menus == ["4"])
    }

    /// A menu was open on the file, the right-click is on the folder: no hover told the layer.
    @Test func aClickOnAnotherElementOpensThatElementsMenu() async throws {
        let chart = try await Chart.ready(drawnOn: Self.file)
        defer { chart.close() }
        chart.rightClick(on: Self.folder)
        // Held back: not the file's menu, and none yet.
        #expect(chart.menus.isEmpty)
        try await chart.menuBuilt()
        #expect(chart.menus == ["9"])
        #expect(chart.clicks == 1)
    }

    /// An item of the menu ran (the layer's menu is on nothing) and the pointer stayed.
    @Test func aClickAfterTheMenuActedOpensTheElementsMenu() async throws {
        let chart = try await Chart.ready(drawnOn: .nothing)
        defer { chart.close() }
        chart.rightClick(on: Self.file)
        #expect(chart.menus.isEmpty)
        try await chart.menuBuilt()
        #expect(chart.menus == ["4"])
    }

    @Test func clicksOneAfterTheOtherEachOpenTheirOwnMenu() async throws {
        let chart = try await Chart.ready(drawnOn: Self.file)
        defer { chart.close() }
        for (target, title) in [(Self.folder, "9"), (.center, "center"), (Self.file, "4"), (Self.folder, "9")] {
            chart.menus = []
            chart.rightClick(on: target)
            try await chart.menuBuilt()
            #expect(chart.menus == [title])
        }
    }

    @Test func aClickOnNoElementOpensNoMenu() async throws {
        let chart = try await Chart.ready(drawnOn: Self.file)
        defer { chart.close() }
        chart.rightClick(on: .nothing)
        // The layer draws itself with its menu on nothing; a held click would come back by then.
        try await chart.drawn { chart.drawnOn == .nothing }
        try await Task.sleep(for: .milliseconds(50))
        #expect(chart.menus.isEmpty)
        // The layer's menu is on nothing now; the next click on an element still opens its menu.
        chart.rightClick(on: Self.folder)
        try await chart.menuBuilt()
        #expect(chart.menus == ["9"])
    }

    /// While the chart takes no click (work under way) the probe leaves the click alone.
    @Test func aClickTheChartHasNoSayOnGoesOnAsItIs() async throws {
        let chart = try await Chart.ready(drawnOn: Self.file)
        defer { chart.close() }
        chart.hasSay = false
        chart.rightClick(on: Self.folder)
        #expect(chart.menus == ["4"])
    }
}

/// A stand-in for a chart's pointer layer: the menu's element as state, set by the click as the
/// layers set it, a context menu built on it, and the probe behind.
@MainActor @Observable
private final class Chart {
    /// What the next right-click is on: the layers hit-test the chart, this says it.
    @ObservationIgnored var next: ChartMenuTarget = .nothing
    @ObservationIgnored var hasSay = true
    /// The menus SwiftUI built for the clicks so far, each by its one item's title.
    @ObservationIgnored var menus: [String] = []
    /// The clicks the probe told the layer.
    @ObservationIgnored var clicks = 0
    /// What the layer last drew its menu on.
    @ObservationIgnored var drawnOn: ChartMenuTarget = .nothing
    /// The pointer's place as the hover would give it: where the probe is told the pointer is.
    static let pointer = CGPoint(x: 40, y: 60)
    private static let size = CGSize(width: 200, height: 200)

    /// The pointer has come over the layer: the hover gives its place from then on.
    private var hovered = false
    /// The probe has read the pointer's place: it is in the window and knows where a click falls.
    @ObservationIgnored private var probeAsked = false
    @ObservationIgnored private var window: NSWindow?

    /// A chart in its window, its probe ready to tell clicks: as a layer is once the pointer has
    /// been over it.
    static func ready(drawnOn target: ChartMenuTarget) async throws -> Chart {
        let chart = Chart(drawnOn: target)
        // The probe checks the pointer's place when the hover first gives one.
        chart.hovered = true
        try await chart.drawn { chart.probeAsked }
        return chart
    }

    private init(drawnOn target: ChartMenuTarget) {
        // Off every screen: nothing to see, and no click of the user's reaches it.
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: Self.size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = Host(rootView: Layer(chart: self, target: target))
        host.chart = self
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        self.window = window
    }

    /// Waits for `condition`, having the window draw what changed meanwhile: off screen, nothing
    /// else asks it to.
    func drawn(until condition: @MainActor () -> Bool) async throws {
        try await waitUntil {
            window?.contentView?.layoutSubtreeIfNeeded()
            window?.displayIfNeeded()
            return condition()
        }
    }

    /// Waits until SwiftUI has built a menu for a click.
    func menuBuilt() async throws {
        try await drawn { !menus.isEmpty }
    }

    /// Takes the layer down (its probe stops watching the app's clicks and menus) and closes the
    /// window.
    func close() {
        window?.contentView = nil
        window?.close()
        window = nil
    }

    /// A right-click in the middle of the layer, on `target`: the button down, then up.
    func rightClick(on target: ChartMenuTarget) {
        guard let window else { return }
        next = target
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: Self.size.width / 2, y: Self.size.height / 2), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0)
            else { continue }
            NSApp.sendEvent(event)
        }
    }

    private struct Layer: View {
        let chart: Chart
        @State var target: ChartMenuTarget

        var body: some View {
            let _ = chart.drawnOn = target
            Color.clear
                .contentShape(Rectangle())
                .contextMenu {
                    switch target {
                    case .nothing: EmptyView()
                    case .center: Button("center") {}
                    case let .node(node, _, _): Button(String(node)) {}
                    }
                }
                .background {
                    ChartMenuProbe(pointer: chart.hovered ? Chart.pointer : nil, target: target) { _ in
                        guard chart.hasSay else { return nil }
                        chart.clicks += 1
                        target = chart.next
                        return chart.next
                    } opened: { _, _ in
                    } closed: { _ in
                    } pointerInWindow: { _ in
                        chart.probeAsked = true
                        // `pointer` in the window's coordinates (origin at the bottom left).
                        return NSPoint(x: Chart.pointer.x, y: Chart.size.height - Chart.pointer.y)
                    }
                }
                .frame(width: Chart.size.width, height: Chart.size.height)
        }
    }

    /// Records the menu SwiftUI builds for a click, and shows none.
    private final class Host: NSHostingView<Layer> {
        weak var chart: Chart?

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event)
            chart?.menus.append(menu.map { $0.items.map(\.title).joined(separator: ",") } ?? "none")
            return nil
        }
    }
}
