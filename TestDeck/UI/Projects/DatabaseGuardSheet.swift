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
    private var database: String { verdict.database ?? tr("the database") }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            HStack(alignment: .top, spacing: DeckMetrics.spacingM) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("This run could change a database that is not a test database"))
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(tr("Environment: {1}", "\(pending.profile.name)"))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
                ForEach(Array(verdict.reasons.enumerated()), id: \.offset) { _, reason in
                    NoticeBanner(tone: .error, message: reason)
                }
            }

            SectionCard(tr("Database the tests will use")) {
                ForEach(verdict.settings.filter { $0.value != nil }) { setting in
                    InfoRow(title: setting.key, value: setting.value ?? "", caption: setting.source, monospaced: true)
                }
                InfoRow(title: tr("Host"), value: hostDescription)
            }

            if !verdict.destructiveTraits.isEmpty {
                SectionCard(tr("Tests that reset the database")) {
                    InfoRow(title: tr("Traits"), value: verdict.destructiveTraits.joined(separator: ", "), monospaced: true)
                    InfoRow(title: tr("Declared in"), value: verdict.destructiveFiles.prefix(6).joined(separator: "\n")
                            + (verdict.destructiveFiles.count > 6 ? tr("\n… {1} more", "\(verdict.destructiveFiles.count - 6)") : ""),
                            monospaced: true)
                }
            }

            Text(tr("To make it safe, set a dedicated test database in .env.testing or phpunit.xml (e.g. DB_DATABASE={1}_testing), or use SQLite in memory. Docker does not isolate the database on its own.", "\(database)"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $understood) {
                Text(tr("I understand that these tests may modify or erase data in “{1}”.", "\(database)"))
            }
            .toggleStyle(.checkbox)

            HStack {
                Text(tr("TestDeck will not ask again while this configuration stays the same."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(tr("Cancel"), role: .cancel) {
                    session.pendingConfirmation = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(tr("Run Anyway"), role: .destructive) {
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
        case .local: tr("This Mac")
        case .container: tr("Docker service of the project")
        case .privateNetwork: tr("Local network")
        case .external: tr("External server")
        }
    }
}
