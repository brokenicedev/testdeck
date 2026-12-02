import DeckDesign
import SwiftUI
import TestDeckKit

/// Confirmation before running tests against a database that looks unsafe: effective values
/// with their source, the reasons, the destructive traits involved. "Run Anyway" requires an
/// explicit acknowledgement and is remembered only for this exact configuration.
struct DatabaseGuardSheet: View {
    let pending: ProjectSession.PendingRun
    let session: ProjectSession
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var understood = false

    private var verdict: DatabaseGuard.Verdict { pending.verdict }
    private var database: String { verdict.database ?? "the database" }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            HStack(alignment: .top, spacing: DeckMetrics.spacingM) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text("This run could change a database that is not a test database")
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Environment: \(pending.profile.name)")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
                ForEach(Array(verdict.reasons.enumerated()), id: \.offset) { _, reason in
                    NoticeBanner(tone: .error, message: reason)
                }
            }

            SectionCard("Database the tests will use") {
                ForEach(verdict.settings.filter { $0.value != nil }) { setting in
                    InfoRow(title: setting.key, value: setting.value ?? "", caption: setting.source, monospaced: true)
                }
                InfoRow(title: "Host", value: hostDescription)
            }

            if !verdict.destructiveTraits.isEmpty {
                SectionCard("Tests that reset the database") {
                    InfoRow(title: "Traits", value: verdict.destructiveTraits.joined(separator: ", "), monospaced: true)
                    InfoRow(title: "Declared in", value: verdict.destructiveFiles.prefix(6).joined(separator: "\n")
                            + (verdict.destructiveFiles.count > 6 ? "\n… \(verdict.destructiveFiles.count - 6) more" : ""),
                            monospaced: true)
                }
            }

            Text("To make it safe, set a dedicated test database in .env.testing or phpunit.xml (e.g. DB_DATABASE=\(database)_testing), or use SQLite in memory. Docker does not isolate the database on its own.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $understood) {
                Text("I understand that these tests may modify or erase data in “\(database)”.")
            }
            .toggleStyle(.checkbox)

            HStack {
                Text("TestDeck will not ask again while this configuration stays the same.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) {
                    session.pendingConfirmation = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Run Anyway", role: .destructive) {
                    let pending = pending
                    dismiss()
                    Task {
                        do { try await session.confirm(pending) }
                        catch { appState.show(.error, error.localizedDescription) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!understood)
            }
        }
        .padding(24)
        .frame(width: 600)
    }

    private var hostDescription: String {
        switch verdict.hostKind {
        case .none: "File / in memory (SQLite)"
        case .local: "This Mac"
        case .container: "Docker service of the project"
        case .privateNetwork: "Local network"
        case .external: "External server"
        }
    }
}
