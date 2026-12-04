import SwiftUI

/// The Settings window (⌘,): the app's language (#100) and the check for a new version (#105).
struct SettingsView: View {
    @Bindable var language: LanguageSetting
    @Bindable var updates: UpdateModel

    var body: some View {
        Form {
            Section {
                Picker("Lingua", selection: $language.choice) {
                    Text("Lingua del sistema").tag(AppLanguage.system)
                    Divider()
                    // Each in its own language, whatever the app's: the one to find when lost.
                    Text(verbatim: "Italiano").tag(AppLanguage.italian)
                    Text(verbatim: "English").tag(AppLanguage.english)
                }
            } footer: {
                if language.needsRelaunch {
                    HStack(alignment: .firstTextBaseline) {
                        Text("MacSpace userà questa lingua dal prossimo avvio.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Riavvia ora") { LanguageSetting.relaunch() }
                    }
                }
            }

            Section {
                Toggle("Controlla gli aggiornamenti all'avvio", isOn: $updates.checksAtLaunch)
                LabeledContent {
                    HStack {
                        if case .available = updates.state {
                            Button("Scarica") { updates.openDownloadPage() }
                        }
                        Button("Controlla ora") { Task { await updates.checkNow() } }
                            .disabled(updates.state == .checking || updates.current == nil)
                    }
                } label: {
                    Text(verbatim: updateStatus)
                }
            } header: {
                Text("Aggiornamenti")
            } footer: {
                Text("Il controllo chiede a GitHub qual è l'ultima versione: non invia nulla sul tuo Mac. MacSpace non scarica né installa niente da solo.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The running version, or what the last check found.
    private var updateStatus: String {
        let current = updates.current?.text ?? ""
        return switch updates.state {
        case .unknown: "MacSpace \(current)"
        case .checking: String(localized: "Controllo in corso…")
        case .upToDate: String(localized: "MacSpace \(current) è la versione più recente")
        case let .available(version): String(localized: "È disponibile MacSpace \(version.text)")
        case .failed: String(localized: "Controllo non riuscito: riprova più tardi")
        }
    }
}
