import SwiftUI

/// The Settings window (⌘,): the app's language (#100).
struct SettingsView: View {
    @Bindable var language: LanguageSetting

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
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
