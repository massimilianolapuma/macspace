import SwiftUI

/// The sheet a launch without Full Disk Access owes (`AccessModel.notice`): what it is for, or that
/// it is gone since the last launch, and where to give it.
struct AccessSheet: View {
    let access: AccessModel
    /// The words the sheet opened with: they stay while it closes, the notice gone.
    @State private var lost: Bool

    init(access: AccessModel) {
        self.access = access
        _lost = State(initialValue: access.notice == .lost)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(.quaternary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(lost ? "MacSpace non ha più l'accesso completo al disco" : "Serve l'accesso completo al disco")
                        .font(.title3.weight(.semibold))
                    Text(lost
                        ? "Di solito succede dopo un aggiornamento: per macOS ogni versione è un'app nuova. Se MacSpace è già nell'elenco, toglilo e aggiungilo di nuovo. Senza accesso, le cartelle non leggibili saranno segnate."
                        : "Per vedere tutto lo spazio, MacSpace deve poter leggere anche le cartelle di sistema e la Libreria. Puoi analizzare anche senza: le cartelle non leggibili saranno segnate. Se MacSpace è già nell'elenco, toglilo e aggiungilo di nuovo.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Privacy e sicurezza › Accesso completo al disco › MacSpace", systemImage: "gearshape")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            HStack {
                Spacer()
                Button("Continua senza") { access.goOnWithout() }
                    .keyboardShortcut(.cancelAction)
                Button("Apri Impostazioni di Sistema") { access.openSettings() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 500)
    }
}
