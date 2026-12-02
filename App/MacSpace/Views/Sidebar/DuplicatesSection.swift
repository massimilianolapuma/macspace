import MacSpaceCore
import SwiftUI

/// The "Duplicati" section after the suggestions (#42): the on-demand search with its warning and
/// progress, then the groups of identical files, each copy ticked unless it is the one to keep.
struct DuplicatesSection: View {
    let model: ScanModel
    @Environment(\.colorScheme) private var scheme
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch model.duplicates {
            case .idle:
                idle
            case let .searching(progress):
                searching(progress)
            case let .found(search):
                DuplicatesResult(model: model, search: search)
            }
        }
        .alert(Text("La ricerca legge il contenuto dei file: può richiedere alcuni minuti e scaldare il Mac. Continuare?"),
               isPresented: $confirming) {
            Button("Annulla", role: .cancel) {}
            Button("Cerca") { model.startDuplicateSearch() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 3) {
            DuplicatesTitle()
            Text("Trova file identici di almeno 1 MB. Legge il contenuto dei file.")
                .font(.caption)
                .foregroundStyle(FusionPalette.secondaryText(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Button("Cerca duplicati…") { confirming = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.canSearchDuplicates)
                .padding(.top, 6)
        }
        .padding(.horizontal, WindowLayout.chromeBleed)
        .padding(.vertical, 7)
    }

    private func searching(_ progress: DuplicateProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DuplicatesTitle()
            ProgressView(value: Double(min(progress.done, progress.total)), total: Double(max(progress.total, 1)))
                .controlSize(.small)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Ricerca dei duplicati… \(Formatters.bytes(progress.done)) di \(Formatters.bytes(progress.total))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Interrompi") { model.cancelDuplicateSearch() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, WindowLayout.chromeBleed)
        .padding(.vertical, 7)
    }
}

/// "Duplicati", as the suggestions' titles.
private struct DuplicatesTitle: View {
    var trailing: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Duplicati")
            Spacer(minLength: 6)
            if let trailing { Text(verbatim: trailing).monospacedDigit() }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(FusionPalette.primaryText(scheme))
        .accessibilityAddTraits(.isHeader)
    }
}

/// A finished search: header, notes, groups, and the section's own "Sposta nel Cestino…".
private struct DuplicatesResult: View {
    let model: ScanModel
    let search: DuplicateSearch
    @Environment(\.colorScheme) private var scheme
    /// The groups shown open; the first (largest) one opens with the result.
    @State private var open: Set<NodeID> = []
    @State private var openedFirst = false
    @State private var showsAll = false
    @State private var hoveringHeader = false

    /// Groups shown before "Mostra tutti".
    static let collapsedCount = 10

    var body: some View {
        let ticked = model.tickedDuplicates(search)
        let copies = search.groups.reduce(0) { $0 + $1.copies.count }
        let hidden = search.groups.count - Self.collapsedCount
        VStack(alignment: .leading, spacing: 2) {
            header
            notes
            if search.groups.isEmpty {
                Text("Nessun duplicato di almeno 1 MB")
                    .font(.callout)
                    .foregroundStyle(FusionPalette.primaryText(scheme))
                    .padding(.horizontal, WindowLayout.chromeBleed)
                    .padding(.vertical, 4)
            } else {
                ForEach(showsAll || hidden <= 0 ? search.groups : Array(search.groups.prefix(Self.collapsedCount))) { group in
                    DuplicateGroupRows(model: model, group: group, isOpen: Binding(
                        get: { open.contains(group.id) },
                        set: { if $0 { open.insert(group.id) } else { open.remove(group.id) } }))
                }
                if hidden > 0 {
                    Button(showsAll ? "Mostra meno" : "Mostra tutti (\(search.groups.count))") { showsAll.toggle() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .padding(.leading, WindowLayout.chromeBleed + WindowLayout.rowSlot + WindowLayout.checkboxTextGap)
                        .padding(.vertical, 2)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        // Every copy at once, in the groups' first column (#45).
                        SectionTickBox(state: model.bulkTickState(of: search), action: model.bulkTickAction(of: search),
                                       isEnabled: model.canApplyBulkTick(to: search)) { model.applyBulkTick(to: search) }
                        HStack(spacing: 4) {
                            Text("\(ticked.count) di \(copies)")
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text(verbatim: Formatters.bytes(ticked.reduce(0) { $0 + $1.record.length }))
                        }
                        .monospacedDigit()
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                        .font(.caption)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                        .padding(.leading, WindowLayout.checkboxTextGap)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    TrashButton(model: model, prominent: false, isEnabled: !ticked.isEmpty) {
                        model.requestDuplicateTrash()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, WindowLayout.chromeBleed)
                .padding(.top, 6)
            }
        }
        .onAppear {
            guard !openedFirst, let first = search.groups.first else { return }
            openedFirst = true
            open.insert(first.id)
        }
    }

    private var allCopies: Set<NodeID> { Set(search.groups.flatMap(\.copies).map(\.node)) }

    /// Title and recoverable space; a click outlines every copy in the chart.
    private var header: some View {
        let ids = allCopies
        let highlighted = model.isHighlighted(ids)
        return Button { model.toggleHighlight(ids) } label: {
            DuplicatesTitle(trailing: search.groups.isEmpty ? nil
                            : String(localized: "\(Formatters.bytes(search.recoverable)) recuperabili"))
                .padding(.horizontal, WindowLayout.chromeBleed)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(FusionPalette.primaryText(scheme).opacity(hoveringHeader ? 0.05 : 0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(FusionPalette.primaryText(scheme).opacity(highlighted ? 0.55 : 0), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ids.isEmpty)
        .onHover { hoveringHeader = $0 }
        .pointerStyle(.link)
        .help(highlighted ? Text("Togli l'evidenziazione") : Text("Evidenzia nel grafico"))
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    /// Whether it was cancelled or some files could not be read, and "Cerca di nuovo".
    private var notes: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if search.wasCancelled {
                    Text("Ricerca interrotta: i risultati possono essere incompleti")
                }
                if search.unreadable > 0 {
                    Text("\(search.unreadable) file non leggibili")
                }
            }
            .font(.caption)
            .foregroundStyle(FusionPalette.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Cerca di nuovo") { model.startDuplicateSearch() }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(!model.canSearchDuplicates)
        }
        .padding(.horizontal, WindowLayout.chromeBleed)
        .padding(.bottom, 4)
    }
}

/// One group: a disclosure row (name, copies, size), then its copies when open.
private struct DuplicateGroupRows: View {
    let model: ScanModel
    let group: DuplicateGroup
    @Binding var isOpen: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: WindowLayout.rowSlot)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: (group.original.path as NSString).lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(FusionPalette.primaryText(scheme))
                            Spacer(minLength: 6)
                            Text(verbatim: Formatters.bytes(group.length))
                                .monospacedDigit()
                                .foregroundStyle(FusionPalette.secondaryText(scheme))
                                .fixedSize()
                        }
                        HStack(spacing: 4) {
                            Text("\(group.copies.count) copie")
                            if group.isCloneOnly {
                                Text(verbatim: "·").accessibilityHidden(true)
                                Text("non occupano spazio doppio")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                    }
                    .padding(.leading, WindowLayout.checkboxTextGap)
                }
                .padding(.leading, WindowLayout.chromeBleed)
                .padding(.trailing, WindowLayout.chromeBleed)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(FusionPalette.primaryText(scheme).opacity(hovering ? 0.07 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isOpen ? Text("Aperto") : Text("Chiuso"))
            if isOpen {
                ForEach(group.copies) { copy in
                    DuplicateCopyRow(model: model, group: group, copy: copy)
                }
            }
        }
    }
}

/// One copy: its tick (disabled on the last unticked copy of the user's own), where it is and its
/// role; a click shows it.
private struct DuplicateCopyRow: View {
    let model: ScanModel
    let group: DuplicateGroup
    let copy: DuplicateCopy
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let ticked = model.isTicked(copy, in: group)
        let block = model.tickBlock(copy, in: group)
        let enabled = block == nil
        let role = group.role(of: copy)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Toggle(isOn: Binding(get: { ticked }, set: { model.setTicked(copy, in: group, $0) })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!enabled)
                .help(Self.blockReason(block) ?? Text(verbatim: ""))
                .frame(width: WindowLayout.rowSlot)
                .padding(.leading, WindowLayout.chromeBleed + WindowLayout.rowSlot)
                .accessibilityHidden(true)
            // The role's label on a line of its own: the path keeps the row's whole width, and the
            // label sits beside no button (a tooltip inside a button's label never shows: the
            // button's own covers it). A click on either line shows the copy.
            VStack(alignment: .leading, spacing: 0) {
                Button { model.reveal(copy.node) } label: {
                    Text(verbatim: Self.displayPath(copy.path, root: model.shownRootPath))
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(FusionPalette.primaryText(scheme))
                        .padding(.top, 4)
                        .padding(.bottom, Self.roleLabel(role) == nil ? 4 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(Text(verbatim: copy.path))
                if let label = Self.roleLabel(role) {
                    Text(verbatim: label)
                        .font(.caption)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                        .help(role == .foreign
                              ? Text("Un altro utente potrebbe modificarla, sostituirla o rimuoverla: non conta come la copia che resta")
                              : Text(verbatim: copy.path))
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.reveal(copy.node) }
                        .pointerStyle(.link)
                }
            }
            .padding(.leading, WindowLayout.checkboxTextGap)
        }
        .padding(.trailing, WindowLayout.chromeBleed)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(FusionPalette.primaryText(scheme).opacity(hovering ? 0.07 : 0))
        )
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: Self.displayPath(copy.path, root: model.shownRootPath)))
        .accessibilityValue(Text(verbatim: [ticked ? String(localized: "Spuntato") : String(localized: "Non spuntato"),
                                            Self.roleLabel(role)]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(.isToggle)
        .accessibilityHint(Self.blockReason(block) ?? Text(verbatim: ""))
        // Only a change the tick allows: none on a copy that must stay.
        .accessibilityActions {
            if enabled {
                Button(ticked ? "Togli la spunta" : "Spunta") { model.setTicked(copy, in: group, !ticked) }
            }
        }
        .finderActions { model.revealInFinder(paths: [copy.path]) } copy: { model.copyPaths(paths: [copy.path]) }
        .previewAction(.available) { model.preview(paths: [copy.path], clicked: copy.path) }
        .contextMenu { DuplicateRowMenu(model: model, copy: copy, group: group) }
    }

    /// The role's label after the path, also read by VoiceOver.
    static func roleLabel(_ role: DuplicateCopyRole) -> String? {
        switch role {
        case .original: String(localized: "(originale)")
        case .foreign: String(localized: "(accessibile ad altri)")
        case .copy: nil
        }
    }

    /// Why the tick cannot be set, for its tooltip and VoiceOver's hint.
    static func blockReason(_ block: DuplicateTickBlock?) -> Text? {
        switch block {
        case .allForeign: Text("Accessibili ad altri: restano tutte")
        case .lastOwnCopy: Text("Almeno una tua copia resta")
        case nil: nil
        }
    }

    /// The path as the Finder names it (localized folder names), from the analysed folder when it
    /// is inside it, else from the home when it is inside that: the part that tells copies apart.
    static func displayPath(_ path: String, root: String) -> String {
        let fm = FileManager.default
        let shown = fm.componentsToDisplay(forPath: path) ?? path.split(separator: "/").map(String.init)
        let home = fm.homeDirectoryForCurrentUser.path
        for base in [root, home] where base != "/" && path.hasPrefix(base + "/") {
            if let baseShown = fm.componentsToDisplay(forPath: base), baseShown.count < shown.count {
                return shown.dropFirst(baseShown.count).joined(separator: "/")
            }
        }
        return shown.joined(separator: "/")
    }
}
