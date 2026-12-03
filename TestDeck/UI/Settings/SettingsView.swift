import DeckDesign
import SwiftUI

/// Settings window: tabs as in LaraDeck's `SettingsView`. Tabs are added with the features
/// they configure (Editor, Commands, Notifications…).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            ThemeSettingsView()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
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
    private let editors = ExternalApps.editors
    private let terminals = ExternalApps.terminals

    var body: some View {
        Form {
            Section {
                appPicker("Editor", selection: $editor, apps: editors)
                appPicker("Terminal", selection: $terminal, apps: terminals)
            } header: {
                Text("Open projects with")
            } footer: {
                Text("Only installed apps are listed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Notify when a run ends in the background", isOn: $notifyRuns)
            } header: {
                Text("Notifications")
            } footer: {
                Text("Useful with Watch Mode and long runs: a notification with the result when TestDeck is not in front.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Stepper(value: $keepRuns, in: 10...5000, step: 10) {
                    LabeledContent("Runs kept per project", value: "\(keepRuns)")
                }
            } header: {
                Text("History")
            } footer: {
                Text("Older runs, their results and output files are deleted automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                LabeledContent("Version", value: updater.currentVersion)
                HStack {
                    Text(updater.lastCheck.map { "Last checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("New versions are published on GitHub; TestDeck asks before installing them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func appPicker(_ title: String, selection: Binding<String>, apps: [ExternalApp]) -> some View {
        if apps.isEmpty {
            LabeledContent(title, value: "None installed")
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
