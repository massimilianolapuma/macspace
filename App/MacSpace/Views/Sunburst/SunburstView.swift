import MacSpaceCore
import SwiftUI

/// Pointer state the chart's hover layers share. Kept out of `SunburstView.body`, so a hover
/// change never redraws the rings.
@MainActor @Observable
final class ChartHover {
    /// The pointer is over the center disc.
    var overCenter = false
}

/// The interactive sunburst: rings of the three levels below `model.center`.
///
/// Layers, bottom to top: the rings canvas (fills, separators, labels), which redraws only when
/// the arcs change or animate; the hover layer, which exists only while a sector is hovered or
/// the center disc is a target, and draws just that; the selection layer, which exists only while
/// something is selected or highlighted; the center label; and the pointer layer, which tracks the
/// mouse. `body` reads neither `model.hovered` nor `hover`, so hovering redraws only the small
/// layers that show it.
struct SunburstView: View {
    let model: ScanModel
    /// Changing it only repaints the arcs; it never retargets or animates them.
    let colorMode: ColorMode

    @State private var motion = SunburstMotion()
    /// The center `motion` is showing; tells refreshes apart from navigation.
    @State private var motionCenter: NodeID = FileTree.root
    @State private var animating = false
    @State private var motionGeneration = 0
    @State private var hover = ChartHover()
    @State private var labels = LabelPlanner()
    @State private var volumeShown = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let geometry = ChartGeometry(size: proxy.size)
            let moving = animating || showsPlaceholderMotion
            let generation = motionGeneration
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moving)) { timeline in
                    let date = moving ? timeline.date : .distantFuture
                    // Rasterized off the main thread: during a scan it redraws on refreshes.
                    Canvas(rendersAsynchronously: true) { context, _ in
                        Perf.interval("canvas draw") {
                            draw(in: &context, geometry: geometry, generation: generation, date: date)
                        }
                    }
                }
                SunburstHoverLayer(model: model, hover: hover, motion: motion, labels: labels,
                                   generation: generation, geometry: geometry, canGoUp: canGoUp,
                                   colorMode: colorMode, moving: moving)
                SunburstSelectionLayer(model: model, motion: motion, geometry: geometry, moving: moving)
                centerLabel(geometry)
                    .position(geometry.center)
                    .allowsHitTesting(false)
                SunburstPointerLayer(model: model, motion: motion, motionGeneration: motionGeneration,
                                     geometry: geometry, canGoUp: canGoUp, total: centerSize, hover: hover)
                diskHelp(geometry)
            }
        }
        .accessibilityElement(children: .ignore)
        .modifier(ChartAccessibility.Label(model: model))
        .chartUpAction(enabled: canGoUp) { model.goUp() }
        .accessibilityChildren { accessibleSegments }
        .onAppear {
            motion.retarget(to: model.segments, change: .refresh, at: .now, animated: false)
            motionCenter = model.center
        }
        .onChange(of: model.segments) { old, new in
            retarget(from: old, to: new)
        }
        .task(id: motionGeneration) {
            guard animating else { return }
            try? await Task.sleep(for: .seconds(motion.duration + 0.03))
            if !Task.isCancelled { animating = false }
        }
    }

    // MARK: Accessibility

    /// The largest segments as VoiceOver children, each placed on its arc's middle.
    private var accessibleSegments: some View {
        GeometryReader { proxy in
            let geometry = ChartGeometry(size: proxy.size)
            if let disk = model.diskAtRoot {
                // The center's disk line and its tooltip, as one element.
                Color.clear
                    .frame(width: 2 * geometry.centerRadius, height: 2 * geometry.centerRadius)
                    .position(geometry.center)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: disk.explanation(scanned: centerSize)))
                    // Without a pointer too, the center opens the volume's details (review I4).
                    .accessibilityAddTraits(model.volumeDetails == nil ? [] : .isButton)
                    .accessibilityAction(named: Text("Dettagli del volume")) {
                        if model.volumeDetails != nil { volumeShown = true }
                    }
            }
            ForEach(LargestElements.of(model.segments) { $0.size }) { segment in
                let subject = SegmentTooltip.Subject(segment: segment, verdict: segment.node.flatMap { model.verdicts[$0] })
                let spot = geometry.point(angle: (segment.startAngle + segment.endAngle) / 2,
                                          radius: geometry.innerRadius(depth: Double(segment.depth) + 0.5))
                Color.clear
                    .frame(width: geometry.ringWidth, height: geometry.ringWidth)
                    .position(spot)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: subject.spokenTitle))
                    .accessibilityValue(Text(verbatim: subject.spokenValue))
                    .chartOpenAction(node: segment.node, hasChildren: segment.hasChildren) { model.drill(into: $0) }
                    .selectionAction(node: segment.node, model: model)
                    .finderActions(node: segment.node, model: model)
                    .mergedAction(isMerged: segment.node == nil) {
                        model.showMerged(parent: segment.parent,
                                         drawnSiblings: model.segments.count { $0.parent == segment.parent && $0.node != nil })
                    }
                    .previewAction(node: segment.node, kind: segment.kind, flags: segment.flags, model: model)
                    .localCopyAction(node: segment.node, model: model)
            }
        }
    }

    // MARK: State

    private var centerSize: UInt64 { model.breadcrumb.last?.size ?? 0 }
    private var canGoUp: Bool { model.breadcrumb.count > 1 }

    /// Before the first rings arrive, a scan shows a sweeping placeholder ring.
    private var showsPlaceholderMotion: Bool { model.isScanning && model.segments.isEmpty }

    private func retarget(from old: [ArcSegment], to new: [ArcSegment]) {
        Perf.interval("retarget") {
            let change: SunburstChange
            if new.isEmpty || old.isEmpty && model.center != motionCenter {
                change = .unrelated
            } else if model.center == motionCenter {
                change = .refresh
            } else if let target = old.first(where: { $0.node == model.center }) {
                change = .zoomIn(start: target.startAngle, end: target.endAngle, depth: Double(target.depth))
            } else if let previous = new.first(where: { $0.node == motionCenter }) {
                change = .zoomOut(start: previous.startAngle, end: previous.endAngle, depth: Double(previous.depth))
            } else {
                change = .unrelated
            }
            motionCenter = model.center
            animating = motion.retarget(to: new, change: change, at: .now,
                                        animated: !reduceMotion && !new.isEmpty)
            motionGeneration += 1
        }
    }

    // MARK: Center

    @ViewBuilder
    private func centerLabel(_ geometry: ChartGeometry) -> some View {
        SunburstCenterLabel(size: centerSize, name: model.breadcrumb.last?.name ?? "", disk: model.diskAtRoot,
                            geometry: geometry)
            .overlay(alignment: .top) {
                CenterChevron(hover: hover, canGoUp: canGoUp)
                    .offset(y: -18)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: centerSize)
            .opacity(model.breadcrumb.isEmpty ? 0 : 1)
    }

    /// The disk line's tooltip, over the whole center disc: the pointer layer below has nothing to
    /// do there at the root (the center only goes up, and the root has no level above).
    @ViewBuilder
    private func diskHelp(_ geometry: ChartGeometry) -> some View {
        if model.diskAtRoot != nil, let volume = model.volumeDetails {
            // A click opens the volume's details (#37): at the root the center has nothing else to do.
            Circle()
                .fill(.clear)
                .contentShape(Circle())
                .frame(width: 2 * geometry.centerRadius, height: 2 * geometry.centerRadius)
                .onTapGesture { if !ChartSelection.isMenuClick { volumeShown = true } }
                // Over the pointer layer's center: the folder shown's menu must be here too (#47).
                .contextMenu { CenterContextMenu(model: model) }
                .help(Text("Dettagli del volume"))
                .popover(isPresented: $volumeShown, arrowEdge: .bottom) { VolumePopover(details: volume) }
                .position(geometry.center)
                .accessibilityHidden(true)
        }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, geometry: ChartGeometry, generation: Int, date: Date) {
        let background = FusionPalette.background(scheme)
        var rings = context
        rings.clip(to: geometry.band, style: FillStyle(eoFill: true))

        let poses = motion.poses(at: date)
        if poses.isEmpty {
            drawPlaceholder(in: &rings, band: geometry.band, geometry: geometry, date: date)
        }

        var drawn: [(path: Path, pose: ArcPose, inner: Double)] = []
        drawn.reserveCapacity(poses.count)
        let hatch = FusionPalette.hatch(scheme)
        for (arc, pose) in poses {
            guard let inner = geometry.drawableInner(pose) else { continue }
            let path = Self.sector(center: geometry.center, inner: inner, outer: inner + geometry.ringWidth,
                                   start: pose.start, end: pose.end)
            let subject = FusionPalette.FillSubject(arc.segment)
            let fill = FusionPalette.fill(subject, mode: colorMode, depth: pose.shadeDepth,
                                          step: pose.shadeStep, scheme: scheme)
            rings.fill(path, with: .color(fill.opacity(pose.alpha)))
            if subject.isHatched(in: colorMode) {
                SafetyDecor.hatch(in: path, color: hatch.opacity(pose.alpha), canvas: geometry.size, in: rings)
            }
            drawn.append((path, pose, inner))
        }
        for item in drawn where geometry.hasSeparator(item.pose, inner: item.inner) {
            rings.stroke(item.path, with: .color(background.opacity(item.pose.alpha)), lineWidth: 1)
        }
        for (arc, pose) in poses {
            guard let outline = FusionPalette.mergedOutline(.init(arc.segment), mode: colorMode, scheme: scheme),
                  let inner = geometry.drawableInner(pose) else { continue }
            MergedOutline.strokeArc(center: geometry.center, inner: inner, outer: inner + geometry.ringWidth,
                                    start: pose.start, end: pose.end, color: outline.opacity(pose.alpha), in: rings)
        }
        labels.prepare(generation: generation, size: geometry.size, mode: colorMode)
        let placed = RingLabel.place(poses, geometry: geometry, planner: labels, in: rings)
        for label in placed {
            let ink = FusionPalette.label(.init(label.segment), mode: colorMode, depth: label.pose.shadeDepth,
                                          step: label.pose.shadeStep, scheme: scheme)
            RingLabel.draw(label, ink: ink, in: rings)
        }
        if colorMode == .deletable {
            // Protected arcs without a label (which carries the lock itself) get a standalone one.
            let labelled = Set(placed.map(\.id))
            var locks = SafetyDecor.Locks()
            for (arc, pose) in poses where arc.isCurrent && !labelled.contains(arc.segment.id) {
                Self.drawLock(arc.segment, pose: pose, geometry: geometry, mode: colorMode, lift: 0, scheme: scheme,
                              locks: &locks, in: rings)
            }
        }

        let disc = Path(ellipseIn: geometry.rect(radius: geometry.centerRadius - 0.5))
        context.fill(disc, with: .color(FusionPalette.centerFill(scheme)))
    }

    /// Faint rings while there is nothing to draw; while scanning, a soft highlight sweeps around
    /// them (with Reduce Motion, they breathe instead).
    private func drawPlaceholder(in context: inout GraphicsContext, band: Path, geometry: ChartGeometry, date: Date) {
        let tone = FusionPalette.ring(lightness: FusionPalette.ringLightness(depth: 2, step: 0, scheme: scheme),
                                      scheme: scheme)
        let time = date == .distantFuture ? 0 : date.timeIntervalSinceReferenceDate
        if !model.isScanning {
            context.fill(band, with: .color(tone.opacity(0.09)))
        } else if reduceMotion {
            let breath = 0.5 + 0.5 * sin(time * 2 * .pi / 2.4)
            context.fill(band, with: .color(tone.opacity(0.08 + 0.16 * breath)))
        } else {
            context.fill(band, with: .color(tone.opacity(0.09)))
            let gradient = Gradient(stops: [
                .init(color: tone.opacity(0), location: 0),
                .init(color: tone.opacity(0), location: 0.4),
                .init(color: tone.opacity(0.5), location: 0.9),
                .init(color: tone.opacity(0), location: 1),
            ])
            let turn = time.truncatingRemainder(dividingBy: 1.8) / 1.8 * 2 * .pi
            context.fill(band, with: .conicGradient(gradient, center: geometry.center, angle: .radians(turn)))
        }
        // Ring boundaries, so the placeholder already reads as the chart to come.
        for depth in 2...3 {
            let r = geometry.innerRadius(depth: Double(depth))
            context.stroke(Path(ellipseIn: geometry.rect(radius: r)),
                           with: .color(FusionPalette.background(scheme)), lineWidth: 1.5)
        }
    }

    /// The lock of a protected `segment` posed at `pose`, at the middle of its arc, when the arc
    /// is at least `SafetyDecor.lockMinSide` across both ways (radially and along its mid radius).
    static func drawLock(_ segment: ArcSegment, pose: ArcPose, geometry: ChartGeometry, mode: ColorMode, lift: Double,
                         scheme: ColorScheme, locks: inout SafetyDecor.Locks, in context: GraphicsContext) {
        let subject = FusionPalette.FillSubject(segment)
        guard subject.isLocked(in: mode), pose.alpha > 0.5, let inner = geometry.drawableInner(pose) else { return }
        let mid = max(inner, 0) + geometry.ringWidth / 2
        guard SafetyDecor.fitsLock(width: mid * (pose.end - pose.start), height: geometry.ringWidth) else { return }
        let ink = FusionPalette.label(subject, mode: mode, depth: pose.shadeDepth, step: pose.shadeStep, lift: lift,
                                      scheme: scheme)
        locks.lock(at: geometry.point(angle: (pose.start + pose.end) / 2, radius: mid), ink: ink, alpha: pose.alpha,
                   in: context)
    }

    static func title(of segment: ArcSegment) -> String {
        // The layout only merges two or more siblings, so "Altri" is always plural.
        segment.node == nil ? String(localized: "Altri \(Formatters.count(segment.otherCount)) elementi") : segment.name
    }

    /// Annular sector between radii, angles from 12 o'clock clockwise.
    static func sector(center: CGPoint, inner: Double, outer: Double, start: Double, end: Double) -> Path {
        var path = Path()
        let inner = max(inner, 0)
        if end - start >= 2 * .pi - 1e-6 {
            path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: 2 * outer, height: 2 * outer))
            path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: 2 * inner, height: 2 * inner))
            return path.normalized(eoFill: true)
        }
        let a0 = Angle.radians(start - .pi / 2), a1 = Angle.radians(end - .pi / 2)
        path.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The center disc's text: the folder's size, its name and, at the root of a finished
/// startup-disk scan, the disk's used space as a fact of its own (never "di <capacity>", which
/// reads as a scan still running).
struct SunburstCenterLabel: View {
    let size: UInt64
    let name: String
    /// Shown as a third, smaller line; nil: none.
    let disk: DiskUsage?
    let geometry: ChartGeometry
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // The disk line hangs under the name: the size and the name never move when it appears.
        HangingLayout(gap: 2) {
            VStack(spacing: 2) {
                CountingText(size) { Text(verbatim: Formatters.bytes($0)) }
                    .font(.system(size: geometry.centerFontSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(FusionPalette.primaryText(scheme))
                Text(verbatim: name)
                    .font(.callout)
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            // Here, not on the layout: the disk line takes the width of this one.
            .frame(width: geometry.centerRadius * 1.6)
            if let disk {
                // A small disc has no room for it on one line: it wraps after the figure.
                Text(verbatim: disk.line)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
                    .lineLimit(2)
            }
        }
        .minimumScaleFactor(0.7)
        .multilineTextAlignment(.center)
    }
}

/// Sized and placed by its first subview alone; a second one hangs `gap` below it, centred and as
/// wide, outside its bounds (the content around never makes room for it, nor moves).
private struct HangingLayout: Layout {
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let main = subviews.first else { return }
        main.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        guard subviews.count > 1 else { return }
        // A finite height, so the text wraps (and scales) to fit the width as it would in a stack.
        let width = ProposedViewSize(width: bounds.width, height: 200)
        let hanging = subviews[1].sizeThatFits(width)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.maxY + gap), anchor: .top,
                          proposal: ProposedViewSize(width: bounds.width, height: hanging.height))
    }
}
