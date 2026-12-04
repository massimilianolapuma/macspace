import MacSpaceCore
import SwiftUI

/// Where a volume's space goes (#37): its APFS container split by volume, what MacSpace counted,
/// the space macOS may purge, and the local snapshots, read when it opens (`VolumeInfo`). Shown
/// from the disk figure; information only, nothing here can be deleted (so nothing uses the
/// accent, which marks what can be).
struct VolumePopover: View {
    let details: VolumeDetails
    @State private var info: VolumeInfo?
    @State private var loaded = false
    @Environment(\.colorScheme) private var scheme

    static let width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let info {
                content(info)
            } else if loaded {
                Text("Dettagli del volume non disponibili")
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
            } else {
                HStack(spacing: WindowLayout.inlineSpacing) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: details.name)
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                }
            }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        // A popover inherits its anchor's environment: the path row keeps its facts to one line.
        .lineLimit(nil)
        .task {
            let path = details.path
            // `diskutil` runs for a moment (0.15 s measured, at most 5 s): never on the main actor.
            info = await Task.detached(priority: .userInitiated) { VolumeInfo.read(volumeAt: path) }.value
            loaded = true
        }
    }

    @ViewBuilder
    private func content(_ info: VolumeInfo) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: details.name)
                .font(.headline)
                .foregroundStyle(FusionPalette.primaryText(scheme))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: WindowLayout.inlineSpacing)
            Text(verbatim: Formatters.bytes(info.capacity))
                .foregroundStyle(FusionPalette.secondaryText(scheme))
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)

        let rows = Self.rows(info)
        bar(rows, capacity: info.capacity)

        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                // Figures end flush with the capacity in the title.
                HStack(spacing: 8) {
                    swatch(row, index: index)
                    Text(verbatim: row.name)
                        .foregroundStyle(FusionPalette.primaryText(scheme))
                        .lineLimit(1)
                    Spacer(minLength: WindowLayout.inlineSpacing)
                    Text(verbatim: Formatters.bytes(row.bytes))
                        .foregroundStyle(FusionPalette.secondaryText(scheme))
                }
                // One element per row for VoiceOver: its name and its figure.
                .accessibilityElement(children: .combine)
            }
        }
        .monospacedDigit()

        Divider()

        VStack(alignment: .leading, spacing: 5) {
            fact(String(localized: "Contati da MacSpace: \(Formatters.bytes(details.counted))"))
            if details.unreadable > 0 {
                fact(details.unreadable == 1 ? String(localized: "1 cartella non leggibile")
                    : String(localized: "\(Formatters.count(details.unreadable)) cartelle non leggibili"), secondary: true)
            }
            fact(String(localized: "Eliminabile (gestito da macOS): ~\(Formatters.bytes(info.purgeable))"))
            snapshots(info.snapshots)
        }
        .monospacedDigit()

        // The figure the user clicked ("Disco: … occupati") is Finder's: tie it to the parts above.
        Text(verbatim: String(localized: "Il Finder mostra \(Formatters.bytes(info.finderUsed)) occupati e \(Formatters.bytes(info.finderAvailable)) disponibili: lo spazio eliminabile conta come disponibile."))
            .font(.caption)
            .foregroundStyle(FusionPalette.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Rows and bar

    /// One line of the breakdown: a container volume, or the free space.
    struct Row {
        let name: String
        let bytes: UInt64
        let isFree: Bool
    }

    /// The container's volumes as named in Italian, then the free space; without the container,
    /// the used space as one row.
    static func rows(_ info: VolumeInfo) -> [Row] {
        var rows = info.parts.map { Row(name: name(of: $0), bytes: $0.bytes, isFree: false) }
        if rows.isEmpty { rows.append(Row(name: String(localized: "Occupato"), bytes: info.used, isFree: false)) }
        rows.append(Row(name: String(localized: "Libero"), bytes: info.free, isFree: true))
        return rows
    }

    static func name(of part: VolumeInfo.Part) -> String {
        switch part.role {
        case .data: String(localized: "Dati")
        case .system: String(localized: "Sistema")
        case .preboot: String(localized: "Avvio")
        case .recovery: String(localized: "Ripristino")
        case .vm: String(localized: "Memoria virtuale")
        case .rest: String(localized: "Altro")
        case .other: part.name
        }
    }

    /// The rows as one bar, each its share of the capacity (never past the whole: shares are
    /// clamped and the free space takes what is left).
    private func bar(_ rows: [Row], capacity: UInt64) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let total = Double(max(capacity, 1))
            HStack(spacing: 1) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    let share = min(Double(row.bytes) / total, 1)
                    segment(row, index: index)
                        .frame(width: max(0, width * share - 1))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func segment(_ row: Row, index: Int) -> some View {
        if row.isFree {
            Rectangle().strokeBorder(FusionPalette.secondaryText(scheme).opacity(0.6), lineWidth: 1)
        } else {
            // Neutral steps from the text's own tone, so each stands out on the popover in either
            // appearance; the biggest volume is the strongest.
            Rectangle().fill(FusionPalette.primaryText(scheme).opacity(Self.tones[min(index, Self.tones.count - 1)]))
        }
    }

    /// Opacity of each volume's tone over the text color, largest first.
    private static let tones: [Double] = [0.85, 0.62, 0.46, 0.34, 0.25, 0.18]

    private func swatch(_ row: Row, index: Int) -> some View {
        segment(row, index: index)
            .frame(width: 9, height: 9)
            .clipShape(RoundedRectangle(cornerRadius: 2))
    }

    // MARK: Facts

    private func fact(_ text: String, secondary: Bool = false) -> some View {
        Text(verbatim: text)
            .foregroundStyle(secondary ? FusionPalette.secondaryText(scheme) : FusionPalette.primaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func snapshots(_ names: [String]?) -> some View {
        switch names {
        case nil:
            fact(String(localized: "Istantanee locali: non disponibili"))
        case let names? where names.isEmpty:
            fact(String(localized: "Istantanee locali: nessuna"))
        case let names?:
            fact(String(localized: "Istantanee locali: \(names.count)"))
            let rows = VolumeInfo.snapshotRows(names)
            ForEach(rows.names, id: \.self) { name in
                Text(verbatim: name)
                    .font(.caption)
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if rows.more > 0 {
                Text("e altre \(rows.more)")
                    .font(.caption)
                    .foregroundStyle(FusionPalette.secondaryText(scheme))
            }
            fact(String(localized: "Dimensione delle istantanee non disponibile"), secondary: true)
        }
    }
}
