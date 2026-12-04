import MacSpaceCore
import SwiftUI

/// The largest items in the current folder, in ring-1 order. Hovering a row lights up its
/// segment or tile; clicking a folder drills into it.
struct BiggestListView: View {
    let model: ScanModel
    let colorMode: ColorMode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.biggest.isEmpty, let folder = model.breadcrumb.last {
                header(folder)
            }
            if model.hasScan {
                rows
            } else {
                ContentUnavailableView {
                    Label("Nessun elemento", systemImage: "list.bullet")
                } description: {
                    Text("Gli elementi più pesanti appariranno qui")
                }
                // Centered on the content area's middle, level with the chart's empty state: the
                // segmented control's block above it is balanced below.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, WindowLayout.windowMargin + WindowLayout.rowHeight)
            }
        }
    }

    /// Back up a level, above the checkbox column, then "Più pesanti in <cartella>" over the names.
    private func header(_ folder: NodeRow) -> some View {
        let parent = model.breadcrumb.dropLast().last
        return HStack(spacing: 0) {
            Button { model.goUp() } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .imageScale(.small)
                    .frame(width: WindowLayout.rowSlot - 2 * CrumbButtonStyle.horizontalPadding,
                           height: WindowLayout.rowSlot - 2 * CrumbButtonStyle.verticalPadding)
            }
            .buttonStyle(CrumbButtonStyle())
            // Disabled, not hidden, at the scan root: the title never moves.
            .disabled(parent == nil)
            .help(parent.map { Text("Torna a \($0.name)") } ?? Text(verbatim: ""))
            .accessibilityLabel(parent.map { Text("Torna a \($0.name)") } ?? Text("Torna su"))
            Text("Più pesanti in \(folder.name)")
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FusionPalette.secondaryText(scheme))
                .padding(.leading, BiggestRow.iconLead)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(height: WindowLayout.rowHeight)
        .padding(.horizontal, WindowLayout.inspectorMargin)
        .padding(.top, WindowLayout.gap)
    }

    /// The largest few, or every child once expanded ("Mostra tutti", #55): lazy, the next page
    /// asked for when the last row loaded comes on screen.
    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    let rows = model.shownRows
                    // The rows a clicked "altri" stood for, while they are lit (rarely: no cost otherwise).
                    let lit: Set<NodeID> = model.mergedFrom.map { Set(rows[min($0, rows.count)...].map(\.id)) } ?? []
                    ForEach(rows) { row in
                        BiggestRow(model: model, row: row, total: model.breadcrumb.last?.size ?? 0,
                                   colorMode: colorMode,
                                   lit: lit.contains(row.id),
                                   hover: { hover(row, $0) },
                                   open: { model.drill(into: row.id) })
                            .id(row.id)
                            .onAppear { if row.id == rows.last?.id { model.loadMoreRows() } }
                    }
                    if model.canExpandList { foot(proxy, first: rows.first?.id) }
                }
                .padding(.horizontal, WindowLayout.inspectorMargin - WindowLayout.chromeBleed)
                .padding(.bottom, WindowLayout.gap)
                .animation(.easeOut(duration: 0.4), value: model.mergedFrom)
            }
            // A clicked "altri" (#55): its first item at the top.
            // Also when the list appears with a target set (the inspector was hidden or on another tab).
            .onChange(of: model.listScrollTarget, initial: true) { _, target in
                guard let target else { return }
                withAnimation { proxy.scrollTo(target, anchor: .top) }
                model.listScrollTarget = nil
            }
        }
    }

    /// "Mostra tutti (N)", or "Mostra meno" once expanded (back to the top of the list).
    private func foot(_ proxy: ScrollViewProxy, first: NodeID?) -> some View {
        HStack {
            if model.listExpanded {
                Button("Mostra meno") {
                    model.collapseList()
                    if let first { proxy.scrollTo(first, anchor: .top) }
                }
            } else {
                Button("Mostra tutti (\(model.biggestTotal))") { model.expandList() }
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.link)
        .font(.caption)
        // Under the rows' names, as in the suggestions.
        .padding(.leading, WindowLayout.chromeBleed + WindowLayout.rowSlot + BiggestRow.iconLead)
        .padding(.vertical, 6)
    }

    private func hover(_ row: NodeRow, _ inside: Bool) {
        if inside {
            model.hoverFirstLevel(row.id)
            model.listFocus = row.id
        } else {
            if model.hoveredNode == row.id { model.hoverFirstLevel(nil) }
            if model.listFocus == row.id { model.listFocus = nil }
        }
    }
}

private struct BiggestRow: View {
    /// From the checkbox column to the kind icon (and the header's title above it).
    static let iconLead = WindowLayout.checkboxTextGap

    let model: ScanModel
    let row: NodeRow
    let total: UInt64
    let colorMode: ColorMode
    /// Lit for a moment: one of the items a clicked "altri" stood for (#55).
    var lit = false
    let hover: (Bool) -> Void
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var canOpen: Bool { row.kind == .directory && row.hasChildren }

    /// Read here, per row, so a hover change re-evaluates the rows only, not the list.
    private var highlighted: Bool { lit || model.hoveredNode == row.id }
    private var preview: PreviewAvailability { PreviewRules.availability(kind: row.kind, flags: row.flags) }

    var body: some View {
        HStack(spacing: 0) {
            selectionSlot
            // Folders are buttons, so they take keyboard focus and VoiceOver can open them.
            if canOpen {
                Button(action: open) { content }
                    .buttonStyle(RowButtonStyle())
                    .pointerStyle(.link)
            } else {
                content
            }
        }
        .background(RowButtonStyle.fill(highlighted: highlighted, pressed: false, scheme: scheme))
        .onHover(perform: hover)
        .accessibilityElement(children: .combine)
        // Spelled out, so VoiceOver says the level and its reason whatever the color mode.
        .accessibilityLabel(Text(verbatim: spokenLabel))
        .accessibilityValue(Text(verbatim: spokenValue))
        .selectionAction(node: row.id, model: model)
        .finderActions(node: row.id, model: model)
        .previewAction(preview) { model.preview([row.id], clicked: row.id) }
        .localCopyAction(node: row.id, model: model)
        .contextMenu { NodeContextMenu(model: model, node: row.id, hasChildren: canOpen, preview: preview) }
    }

    private var verdict: SafetyVerdict? { model.verdicts[row.id] }

    private var isProtected: Bool { (verdict?.level ?? row.safety) == .protected }

    /// The row's checkbox; none for a protected row, which keeps its lock: the one on its detail line
    /// in "Eliminabili", here otherwise. Inside a selected folder the box is ticked and disabled.
    @ViewBuilder
    private var selectionSlot: some View {
        Group {
            if isProtected {
                if colorMode != .deletable {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(FusionPalette.rowSecondaryText(scheme))
                        .help(Text(SafetyLevel.protected.title))
                } else {
                    Color.clear.frame(height: 1)
                }
            } else {
                let selected = model.selection.contains(row.id)
                let inFolder = model.isInsideSelection(row.id)
                Toggle(isOn: Binding(get: { model.isCoveredBySelection(row.id) },
                                     set: { _ in model.toggleSelection(row.id) })) { EmptyView() }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(inFolder)
                    .help(inFolder ? Text("Fa già parte di una cartella selezionata")
                                   : selected ? Text("Deseleziona") : Text("Seleziona"))
            }
        }
        .frame(width: WindowLayout.rowSlot)
        .padding(.leading, WindowLayout.chromeBleed)
        // The row's own "Seleziona"/"Deseleziona" action stands for it.
        .accessibilityHidden(true)
    }

    /// Name, the safety level unless normal, and "Non leggibile" or "Letta in parte".
    private var spokenLabel: String {
        var parts = [row.name]
        if let level = (verdict?.level ?? row.safety).spokenTitle { parts.append(level) }
        if let gap = ReadGap(flags: row.flags) { parts.append(String(localized: gap.title)) }
        return parts.joined(separator: ", ")
    }

    /// Size, the detail line in words (type or last use; nothing extra in "Eliminabili") and the
    /// safety reason.
    private var spokenValue: String {
        var parts = [Formatters.bytes(row.size)]
        switch colorMode {
        case .deletable:
            break
        case .category:
            parts.append(String(localized: "Tipo: \(String(localized: row.category.title))"))
        case .lastUse where isFolderWithContents:
            parts.append(String(localized: "Per lo più: \(String(localized: row.ageBucket.title))"))
        case .lastUse:
            parts.append(String(localized: "Ultimo uso (stimato): \(Formatters.lastUsedAge(row.lastUsed))"))
        }
        if let sentence = verdict?.sentence { parts.append(sentence) }
        return parts.joined(separator: ", ")
    }

    private var isFolderWithContents: Bool { row.kind == .directory && row.hasChildren }

    private var content: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(FusionPalette.rowSecondaryText(scheme))
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(verbatim: row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(FusionPalette.primaryText(scheme))
                    if let gap = ReadGap(flags: row.flags) {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(FusionPalette.rowSecondaryText(scheme))
                            .accessibilityLabel(Text(gap.title))
                            // The same lock for both: the words tell them apart.
                            .help(Text(gap.title))
                    }
                    Spacer(minLength: 6)
                    Text(verbatim: Formatters.bytes(row.size))
                        .monospacedDigit()
                        .foregroundStyle(FusionPalette.rowSecondaryText(scheme))
                }
                detail
                share
            }
        }
        .padding(.leading, Self.iconLead)
        .padding(.trailing, WindowLayout.chromeBleed)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// The row's safety level and reason (Eliminabili), file type (by type), or by last use a
    /// folder's dominant age bucket and a file's relative last use, each with its chart mark.
    /// Worded as the hover card words it: a folder with contents says "Per lo più: <bucket>"; an
    /// empty folder, like a file, its own last use. An ordinary item has no reason: no line.
    @ViewBuilder
    private var detail: some View {
        switch colorMode {
        case .deletable:
            if let verdict, let sentence = verdict.sentence {
                // Up to two lines, so the consequence is not cut off; the help tag has it all.
                RowDetail(text: sentence, lines: 2) {
                    SafetySwatch(level: verdict.level, diameter: ColorDot.size)
                }
                    .help(Text(verbatim: sentence))
            }
        case .category:
            RowDetail(color: FusionPalette.swatch(row.category, scheme: scheme),
                      text: String(localized: row.category.title))
        case .lastUse where isFolderWithContents:
            // A folder: the age of most of its bytes, not of its latest touch.
            RowDetail(color: FusionPalette.swatch(row.ageBucket, scheme: scheme),
                      text: String(localized: "Per lo più: \(String(localized: row.ageBucket.title))"))
        case .lastUse:
            RowDetail(color: FusionPalette.swatch(row.ageBucket, scheme: scheme),
                      text: Formatters.lastUsedAge(row.lastUsed))
        }
    }

    /// Thin bar: the row's share of the current folder.
    private var share: some View {
        GeometryReader { proxy in
            let fraction = total > 0 ? min(Double(row.size) / Double(total), 1) : 0
            Capsule()
                .fill(FusionPalette.secondaryText(scheme).opacity(0.14))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(FusionPalette.secondaryText(scheme).opacity(0.55))
                        .frame(width: max(proxy.size.width * fraction, fraction > 0 ? 2 : 0))
                }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch row.kind {
        case .directory: "folder"
        case .symlink: "link"
        case .file, .other: "doc"
        }
    }
}

/// A small mark (a color dot, or a safety level's marker) and the words it stands for, under a
/// row's name.
private struct RowDetail<Marker: View>: View {
    let text: String
    /// Most lines the text may take before it is cut with "…".
    var lines = 1
    @ViewBuilder let marker: Marker
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            marker
                // Centered on the first line's lowercase letters, also when the text wraps.
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.caption)
                .foregroundStyle(FusionPalette.rowSecondaryText(scheme))
                .lineLimit(lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension RowDetail where Marker == ColorDot {
    init(color: Color, text: String) {
        self.init(text: text) { ColorDot(color: color) }
    }
}

/// A chart color as a small dot with a hairline ring.
private struct ColorDot: View {
    static let size = 7.0

    let color: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(FusionPalette.swatchRing(scheme), lineWidth: 0.5))
            .frame(width: Self.size, height: Self.size)
    }
}

/// Row chrome: the pressed state (the hover/linked highlight is the whole row's, `fill`).
private struct RowButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Self.fill(highlighted: false, pressed: configuration.isPressed, scheme: scheme))
    }

    static func fill(highlighted: Bool, pressed: Bool, scheme: ColorScheme) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(highlighted || pressed ? FusionPalette.rowFill(pressed: pressed, scheme: scheme) : .clear)
    }
}
