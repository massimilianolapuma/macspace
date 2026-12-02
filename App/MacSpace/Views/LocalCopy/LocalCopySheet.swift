import AppKit
import MacSpaceCore
import SwiftUI

/// "Rimuovi copia locale…" (#39): the iCloud items whose local copy goes (they stay in iCloud and
/// download again when opened), and the other providers' items, which MacSpace cannot evict: the
/// Finder's "Rimuovi download" can, so each gets "Mostra nel Finder". Then what was freed and what
/// stayed. Never deletes anything.
struct LocalCopySheet: View {
    let model: ScanModel
    let copies: [LocalCopy]
    let dismiss: () -> Void
    @State private var running = false
    @State private var outcome: EvictOutcome?
    /// Why the last try removed nothing: the model was busy and refused (#84). Shown above the
    /// buttons of the confirmation, which stays up for another try.
    @State private var refusal: LocalCopyRefusal?
    @Environment(\.colorScheme) private var scheme

    private var iCloud: [LocalCopy] { copies.filter(\.isICloud) }
    /// The other providers' items, by provider.
    private var others: [(provider: String, items: [LocalCopy])] {
        Dictionary(grouping: copies.filter { !$0.isICloud }, by: \.provider)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rimuovi copia locale")
                .font(.title3.weight(.semibold))
                .foregroundStyle(FusionPalette.primaryText(scheme))
            if let outcome {
                result(outcome)
            } else {
                confirmation
            }
        }
        .padding(20)
        .frame(width: 480, alignment: .leading)
    }

    // MARK: Confirmation

    @ViewBuilder
    private var confirmation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !iCloud.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        note(String(localized: "I file restano su iCloud Drive; verranno riscaricati quando li apri."))
                        ForEach(iCloud, id: \.node) { row($0) }
                        HStack {
                            Spacer()
                            Text(verbatim: String(localized: "Totale: \(Formatters.bytes(iCloud.reduce(0) { $0 + $1.localBytes }))"))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }
                    }
                }
                ForEach(others, id: \.provider) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        note(String(localized: "\(group.provider): MacSpace non può rimuovere la copia locale. Nel Finder usa «Rimuovi download»."))
                        ForEach(group.items, id: \.node) { item in
                            row(item, finder: true)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 360)
        // Nothing was tried: the confirmation stays, so trying again is one click.
        if let refusal { note(refusal.text) }
        HStack {
            if running {
                ProgressView().controlSize(.small)
            }
            Spacer()
            // Not while it works: the result must be seen (review I4).
            Button("Annulla", action: dismiss)
                .keyboardShortcut(.cancelAction)
                .disabled(running)
            Button("Rimuovi copia locale") {
                // The last try's reason goes with the new try.
                refusal = nil
                running = true
                Task {
                    switch await model.evictLocalCopies(iCloud) {
                    case let .success(done):
                        outcome = done
                    case let .failure(why):
                        refusal = why
                    }
                    running = false
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(iCloud.isEmpty || running || model.trashUnavailableReason != nil)
            .help(model.trashUnavailableReason.map { Text($0) } ?? Text("Rimuove solo la copia su questo Mac"))
        }
    }

    private func row(_ item: LocalCopy, finder: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(FusionPalette.primaryText(scheme))
                .help(Text(verbatim: item.path))
            Spacer(minLength: 8)
            Text(verbatim: Formatters.bytes(item.localBytes))
                .monospacedDigit()
                .foregroundStyle(FusionPalette.secondaryText(scheme))
            if finder {
                Button("Mostra nel Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileSystemPath: item.path)])
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundStyle(FusionPalette.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Result

    @ViewBuilder
    private func result(_ outcome: EvictOutcome) -> some View {
        let freed = outcome.evicted.reduce(UInt64(0)) { $0 + $1.freed }
        Text(verbatim: outcome.evicted.isEmpty
             ? String(localized: "Nessuna copia locale rimossa")
             : String(localized: "Liberati \(Formatters.bytes(freed))"))
            .fontWeight(.semibold)
            .monospacedDigit()
        if !outcome.skipped.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(outcome.skipped, id: \.node) { skipped in
                    HStack(spacing: 8) {
                        Text(verbatim: skipped.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(verbatim: skipped.reason.text)
                            .foregroundStyle(FusionPalette.secondaryText(scheme))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        HStack {
            Spacer()
            Button("Fine", action: dismiss)
                .keyboardShortcut(.defaultAction)
        }
    }
}
