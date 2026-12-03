import DeckDesign
import SwiftUI

/// Settings window: tabs as in LaraDeck's `SettingsView`. Tabs are added with the features
/// they configure (Editor, Commands, Notifications…).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label(tr("General"), systemImage: "gearshape") }
            ThemeSettingsView()
                .tabItem { Label(tr("Appearance"), systemImage: "paintpalette") }
        }
        .frame(width: 600, height: 600)
    }
}

/// General: the editor and terminal that open project folders (only installed apps are listed).
struct GeneralSettingsView: View {
    @AppStorage(ExternalApps.editorKey) private var editor = ""
    @AppStorage(ExternalApps.terminalKey) private var terminal = ""
    @AppStorage(ProjectSession.keepRunsKey) private var keepRuns = 200
    @AppStorage(RunNotifier.enabledKey) private var notifyRuns = true
    @State private var updater = AppUpdater.shared
    @Environment(AppState.self) private var appState
    private let editors = ExternalApps.editors
    private let terminals = ExternalApps.terminals

    var body: some View {
        @Bindable var appState = appState
        Form {
            Section {
                Picker(tr("Language"), selection: $appState.language) {
                    ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0) }
                }
            }
            Section {
                appPicker(tr("Editor"), selection: $editor, apps: editors)
                appPicker(tr("Terminal"), selection: $terminal, apps: terminals)
            } header: {
                Text(tr("Open projects with"))
            } footer: {
                Text(tr("Only installed apps are listed."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(tr("Notify when a run ends in the background"), isOn: $notifyRuns)
            } header: {
                Text(tr("Notifications"))
            } footer: {
                Text(tr("Useful with Watch Mode and long runs: a notification with the result when TestDeck is not in front."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Stepper(value: $keepRuns, in: 10...5000, step: 10) {
                    LabeledContent(tr("Runs kept per project"), value: "\(keepRuns)")
                }
            } header: {
                Text(tr("History"))
            } footer: {
                Text(tr("Older runs, their results and output files are deleted automatically."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(tr("Check for updates automatically"), isOn: $updater.automaticallyChecksForUpdates)
                LabeledContent(tr("Version"), value: updater.currentVersion)
                HStack {
                    Text(updater.lastCheck.map { tr("Last checked {1}", "\($0.formatted(.relative(presentation: .named).locale(Localization.locale)))") } ?? tr("Not checked yet"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Check Now")) { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            } header: {
                Text(tr("Updates"))
            } footer: {
                Text(tr("New versions are published on GitHub; TestDeck asks before installing them."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func appPicker(_ title: String, selection: Binding<String>, apps: [ExternalApp]) -> some View {
        if apps.isEmpty {
            LabeledContent(title, value: tr("None installed"))
        } else {
            // Saved choice if still installed, otherwise the first installed app (same rule as ExternalApps).
            let current = apps.first { $0.id == selection.wrappedValue }?.id ?? apps[0].id
            Picker(title, selection: Binding(get: { current }, set: { selection.wrappedValue = $0 })) {
                ForEach(apps) { app in
                    Label {
                        Text(app.name)
                    } icon: {
                        Image(nsImage: app.icon)
                    }
                    .tag(app.id)
                }
            }
        }
    }
}
