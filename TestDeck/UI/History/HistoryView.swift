import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// History of a project's runs: filters, list, and the selected run's detail
/// (counts, git context, regressions, failures, command, output files).
struct HistoryView: View {
    let project: Project
    let session: ProjectSession
    @Environment(AppState.self) private var appState

    @State private var runs: [RunRecord] = []
    @State private var selectedID: String?
    @State private var search = ""
    @State private var period: Period = .all
    @State private var branch = ""
    @State private var status = ""
    @State private var confirmDeleteAll = false

    enum Period: String, CaseIterable {
        case all, today, week, month
        var label: String {
            switch self {
            case .all: tr("Any time")
            case .today: tr("Today")
            case .week: tr("Last 7 days")
            case .month: tr("Last 30 days")
            }
        }
        var since: Date? {
            let cal = Calendar.current
            switch self {
            case .all: return nil
            case .today: return cal.startOfDay(for: Date())
            case .week: return cal.date(byAdding: .day, value: -7, to: Date())
            case .month: return cal.date(byAdding: .day, value: -30, to: Date())
            }
        }
    }

    private var filtered: [RunRecord] {
        runs.filter { r in
            (period.since.map { r.startedAt >= $0 } ?? true)
                && (branch.isEmpty || r.gitBranch == branch)
                && (status.isEmpty || r.status.rawValue == status)
                && (search.isEmpty || [r.scopeTitle, r.profileName, r.gitSha ?? "", r.gitBranch ?? ""].contains { $0.matchesFilter(search) })
        }
    }

    private var branches: [String] { Array(Set(runs.compactMap(\.gitBranch))).sorted() }

    var body: some View {
        VStack(spacing: DeckMetrics.spacingM) {
            filterRow
            if runs.isEmpty {
                ContentUnavailableView {
                    Label(tr("No runs yet"), systemImage: "clock.arrow.circlepath")
                } description: {
                    Text(tr("Every run is saved here with its results, branch and commit."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .deckCard()
            } else {
                HStack(alignment: .top, spacing: DeckMetrics.spacingM) {
                    runList
                        .frame(width: 380)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, DeckMetrics.pagePadding)
        .padding(.bottom, DeckMetrics.spacingL)
        .task(id: project.id) { await observe() }
        .confirmationDialog(tr("Delete the whole history of {1}?", "\(project.name)"), isPresented: $confirmDeleteAll) {
            Button(tr("Delete All Runs"), role: .destructive) { deleteAll() }
        } message: {
            Text(tr("All runs, results and their output files are deleted. Test statuses in the Explorer are kept until the next run."))
        }
    }

    // MARK: Filters

    private var filterRow: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            FilterField(tr("Search scope, commit, branch"), text: $search, maxWidth: 300)
            FilterMenu(tr("Period"), systemImage: "calendar", selection: $period,
                       options: Period.allCases.map { ($0, $0.label) }, defaultValue: .all)
            if !branches.isEmpty {
                FilterMenu(tr("Branch"), systemImage: "arrow.triangle.branch", selection: $branch,
                           options: [("", tr("All branches"))] + branches.map { ($0, $0) }, defaultValue: "")
            }
            FilterMenu(tr("Result"), systemImage: "line.3.horizontal.decrease.circle", selection: $status,
                       options: [("", tr("All results")), ("passed", tr("Passed")), ("failed", tr("Failed")), ("cancelled", tr("Stopped")),
                                 ("runnerError", tr("Runner error")), ("couldNotRun", tr("Could not run"))],
                       defaultValue: "")
            Spacer()
            if !runs.isEmpty {
                Text(tr("{1} of {2} runs", "\(filtered.count)", "\(runs.count)")).font(.callout).foregroundStyle(.secondary)
                Button(tr("Delete All…"), role: .destructive) { confirmDeleteAll = true }
                    .buttonStyle(.deckOutline(accent: .red, compact: true))
            }
        }
    }

    // MARK: List

    private var runList: some View {
        List(selection: $selectedID) {
            ForEach(filtered) { run in
                RunRow(run: run).tag(run.id)
            }
            .listRowSeparator(.hidden)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .padding(.vertical, DeckMetrics.spacingXS)
        .clipShape(RoundedRectangle(cornerRadius: DeckStyle.cardCornerRadius, style: .continuous))
        .deckCard()
        .overlay {
            if filtered.isEmpty { ContentUnavailableView.search }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let run = runs.first(where: { $0.id == selectedID }) {
            RunDetailView(project: project, session: session, run: run, others: runs.filter { $0.id != run.id },
                          onDelete: { delete(run) })
                .id(run.id)
        } else {
            ContentUnavailableView(tr("Select a run"), systemImage: "list.bullet.rectangle",
                                   description: Text(tr("Its results, failures and regressions appear here.")))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .deckCard()
        }
    }

    // MARK: Data

    private func observe() async {
        guard let store = session.historyStore else { return }
        do {
            for try await list in store.observeRuns(projectId: session.projectID) {
                runs = list
                if selectedID == nil || !list.contains(where: { $0.id == selectedID }) { selectedID = list.first?.id }
            }
        } catch {
            appState.show(.error, tr("Cannot read the history: {1}", "\(error.localizedDescription)"))
        }
    }

    private func delete(_ run: RunRecord) {
        guard let store = session.historyStore else { return }
        do {
            ProjectSession.removeOutputFolders(try store.delete(runIds: [run.id]), under: appState.paths.runs)
        } catch {
            appState.show(.error, error.localizedDescription)
        }
    }

    private func deleteAll() {
        guard let store = session.historyStore else { return }
        do {
            ProjectSession.removeOutputFolders(try store.deleteAll(projectId: session.projectID), under: appState.paths.runs)
        } catch {
            appState.show(.error, error.localizedDescription)
        }
    }
}

// MARK: - Row

private struct RunRow: View {
    let run: RunRecord

    var body: some View {
        HStack(alignment: .top, spacing: DeckMetrics.spacingS) {
            RunStatusIcon(run.runStatus, size: 15)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(run.scopeTitle).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(run.startedAt, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(tr("{1} passed", "\(run.passed)")).foregroundStyle(.green)
                    if run.failures > 0 { Text(tr("{1} failed", "\(run.failures)")).foregroundStyle(.red) }
                    if run.skipped + run.incomplete > 0 { Text(tr("{1} skipped", "\(run.skipped + run.incomplete)")).foregroundStyle(.secondary) }
                    Spacer()
                    if let gate = run.gate { GateBadge(gate: gate) }
                    if let ms = run.durationMs { Text(String(format: "%.1fs", ms / 1000)).foregroundStyle(.secondary) }
                }
                .font(.caption.monospacedDigit())
                if let branch = run.gitBranch ?? run.shortSHA {
                    Text("\(branch)\(run.shortSHA.map { " · \($0)" } ?? "")\(run.gitDirty == true ? " •" : "") · \(run.profileName)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

extension RunRecord {
    var runStatus: RunStatus {
        switch status {
        case .passed: .passed
        case .failed: .failed
        case .runnerError, .couldNotRun, .timedOut: .error
        case .cancelled: .cancelled
        }
    }

    var statusTitle: String {
        switch status {
        case .passed: tr("Passed")
        case .failed: tr("Failed")
        case .runnerError: tr("Runner error")
        case .cancelled: tr("Stopped")
        case .timedOut: tr("Timed out")
        case .couldNotRun: tr("Could not run")
        }
    }
}

// MARK: - Detail

private struct RunDetailView: View {
    let project: Project
    let session: ProjectSession
    let run: RunRecord
    /// The other runs of the History, to compare with.
    let others: [RunRecord]
    let onDelete: () -> Void
    @Environment(AppState.self) private var appState
    @State private var comparing = false
    @State private var outcomes: [TestOutcome] = []
    @State private var regressions: [TestOutcome] = []
    @State private var confirmDelete = false

    private var failing: [TestOutcome] { outcomes.filter { $0.status.isFailure || $0.status == .risky } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
                header
                if let gate = run.gate {
                    SectionCard(tr("Quality Gate — {1}", "\(gate.status.title)")) {
                        GateChecksList(gate: gate)
                    }
                }
                if !regressions.isEmpty {
                    SectionCard(tr("Regressions — passed in the previous run")) {
                        ForEach(regressions) { OutcomeRow(outcome: $0, project: project) }
                    }
                }
                if !failing.isEmpty {
                    SectionCard(tr("Failures ({1})", "\(failing.count)")) {
                        ForEach(failing) { OutcomeRow(outcome: $0, project: project) }
                    }
                }
                context
            }
            .padding(DeckMetrics.spacingL)
        }
        .deckCard()
        .task(id: run.id) { load() }
        .sheet(isPresented: $comparing) {
            CompareRunsSheet(session: session, head: run, candidates: others)
        }
        .confirmationDialog(tr("Delete this run?"), isPresented: $confirmDelete) {
            Button(tr("Delete"), role: .destructive, action: onDelete)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack(spacing: DeckMetrics.spacingS) {
                Label(run.statusTitle, systemImage: run.runStatus.symbol)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(run.runStatus.color)
                Spacer()
                Button {
                    Task {
                        do {
                            // A run from a configuration runs that configuration again (if it still exists).
                            if let id = run.configurationId, let c = session.configurations.first(where: { $0.id == id }) {
                                try await session.run(configuration: c)
                            } else {
                                try await session.run(run.scope)
                            }
                        } catch {
                            appState.show(.error, error.localizedDescription)
                        }
                    }
                } label: {
                    Label(tr("Run Again"), systemImage: "play.fill")
                }
                .buttonStyle(.deckOutline(accent: .green, compact: true))
                .disabled(session.isRunning || session.defaultProfile == nil)
                Button {
                    comparing = true
                } label: {
                    Label(tr("Compare…"), systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.deckOutline(accent: .purple, compact: true))
                .disabled(others.isEmpty)
                .help(tr("Compare this run with another run of the History"))
                ExportMenu(formats: ReportFormat.allCases) { ReportSource(session.report(for: run)) }
                Menu {
                    if let dir = run.outputDirectory {
                        Button(tr("Show Output Files")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir).appendingPathComponent("stdout.log")])
                        }
                    }
                    Divider()
                    Button(tr("Delete Run…"), role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Text(run.scopeTitle).font(.headline)
            HStack(spacing: 6) {
                CountPill(run.passed, "passed", systemImage: "checkmark", color: .green)
                if run.failures > 0 { CountPill(run.failures, "failed", systemImage: "xmark", color: .red) }
                if run.risky > 0 { CountPill(run.risky, "risky", systemImage: "exclamationmark.triangle", color: .orange) }
                if run.skipped + run.incomplete > 0 { CountPill(run.skipped + run.incomplete, "skipped", systemImage: "forward", color: .gray) }
                if !regressions.isEmpty { CountPill(regressions.count, "regressions", systemImage: "arrow.down.right", color: .purple) }
            }
            if let detail = run.statusDetail {
                NoticeBanner(tone: .error, message: detail)
            }
        }
    }

    private var context: some View {
        SectionCard(tr("Details")) {
            InfoRow(title: tr("Started"), value: run.startedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(Localization.locale)))
            if let ms = run.durationMs { InfoRow(title: tr("Duration"), value: String(format: "%.2f s", ms / 1000)) }
            InfoRow(title: tr("Environment"), value: run.profileName)
            if let name = run.configurationName { InfoRow(title: tr("Configuration"), value: name) }
            if let branch = run.gitBranch { InfoRow(title: tr("Branch"), value: branch) }
            if let sha = run.gitSha {
                InfoRow(title: tr("Commit"), value: String(sha.prefix(12)), caption: run.gitDirty == true ? tr("with uncommitted changes") : nil, monospaced: true)
            }
            if let code = run.exitCode { InfoRow(title: tr("Exit code"), value: "\(code)") }
            InfoRow(title: tr("Kind"), value: run.isFullRun ? tr("Full run") : tr("Partial run"))
            VStack(alignment: .leading, spacing: DeckMetrics.spacingXS) {
                Text(tr("Command")).foregroundStyle(.secondary)
                CommandBox(command: run.command)
            }
            .detailRow()
        }
    }

    private func load() {
        outcomes = (try? session.historyStore?.outcomes(runId: run.id)) ?? []
        regressions = (try? session.historyStore?.regressions(runId: run.id)) ?? []
    }
}

private struct OutcomeRow: View {
    let outcome: TestOutcome
    let project: Project

    var body: some View {
        Button {
            if let file = outcome.file {
                Task { try? await ExternalApps.openFile(project.url.appendingPathComponent(file), line: outcome.line) }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingS) {
                RunStatusIcon(RunStatus(rawValue: outcome.status.rawValue) ?? .failed)
                VStack(alignment: .leading, spacing: 2) {
                    Text(outcome.name).lineLimit(1)
                    if let message = outcome.message {
                        Text(message.split(separator: "\n").first.map(String.init) ?? "")
                            .font(.caption)
                            .foregroundStyle(.red.opacity(0.9))
                            .lineLimit(2)
                    }
                    if let file = outcome.file {
                        Text("\(file)\(outcome.line.map { ":\($0)" } ?? "")")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr("Open in the editor"))
        .detailRow()
    }
}
