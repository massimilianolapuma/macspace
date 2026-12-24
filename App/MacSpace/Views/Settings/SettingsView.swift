import SwiftUI

/// The Settings window (⌘,): the app's language (#100), Full Disk Access (#109) and the check
/// for a new version (#105).
struct SettingsView: View {
    @Bindable var language: LanguageSetting
    let access: AccessModel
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
                        Button("Riavvia ora") { AppRelaunch.now() }
                    }
                }
            }

            Section {
                LabeledContent {
                    Button("Apri Impostazioni di Sistema") { access.openSettings() }
                } label: {
                    if access.isGranted {
                        Text("MacSpace ha l'accesso")
                    } else {
                        Text("MacSpace non ha l'accesso")
                    }
                }
            } header: {
                Text("Accesso completo al disco")
            } footer: {
                Text("Dopo ogni aggiornamento di MacSpace va dato di nuovo: per macOS ogni versione è un'app nuova. Se MacSpace è già nell'elenco, toglilo e aggiungilo di nuovo.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle("Controlla gli aggiornamenti all'avvio", isOn: $updates.checksAtLaunch)
                LabeledContent {
                    HStack {
                        updateActions
                    }
                } label: {
                    Text(verbatim: updateStatus)
                }
            } header: {
                Text("Aggiornamenti")
            } footer: {
                Text("Il controllo chiede a GitHub qual è l'ultima versione e non invia alcuna informazione sul tuo Mac. Un aggiornamento viene scaricato solo quando lo chiedi tu, e installato solo se porta la firma di MacSpace.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.refresh()
        }
    }

    /// What can be done about the state shown.
    @ViewBuilder
    private var updateActions: some View {
        switch updates.state {
        case .available, .installFailed:
            if updates.canInstall, case .available = updates.state {
                Button("Aggiorna") { Task { await updates.install() } }
            } else {
                Button("Scarica") { updates.openDownloadPage() }
            }
            checkNow
        case .downloading:
            ProgressView().controlSize(.small)
        case .ready:
            Button("Riavvia ora") { updates.relaunchToInstall() }
        case .unknown, .checking, .upToDate, .failed:
            checkNow
        }
    }

    private var checkNow: some View {
        Button("Controlla ora") { Task { await updates.checkNow() } }
            .disabled(updates.state == .checking || updates.current == nil)
    }

    /// The running version, or what the last check or download came to.
    private var updateStatus: String {
        let current = updates.current?.text ?? ""
        return switch updates.state {
        case .unknown: "MacSpace \(current)"
        case .checking: String(localized: "Controllo in corso…")
        case .upToDate: String(localized: "MacSpace \(current) è la versione più recente")
        case .failed: String(localized: "Controllo non riuscito: riprova più tardi")
        case let .available(version): String(localized: "È disponibile MacSpace \(version.text)")
        case let .downloading(version): String(localized: "Scaricamento di MacSpace \(version.text)…")
        case let .ready(version): String(localized: "MacSpace \(version.text) è pronto: riavvia per installarlo")
        case let .installFailed(_, failure): UpdateText.reason(failure)
        }
    }
}

/// Why an update was not installed, in words: in Settings and in the notice.
enum UpdateText {
    static func reason(_ failure: UpdateFailure) -> String {
        switch failure {
        case .location: String(localized: "MacSpace non può sostituirsi da dove si trova: spostalo in Applicazioni, o scarica la nuova versione")
        case .download: String(localized: "Scaricamento non riuscito: riprova più tardi")
        case .signature: String(localized: "L'aggiornamento scaricato non porta la firma di MacSpace: non è stato installato")
        case .contents: String(localized: "L'aggiornamento scaricato non è valido: non è stato installato")
        case .replace: String(localized: "MacSpace non ha potuto sostituire l'app: scarica la nuova versione")
        }
    }
}
