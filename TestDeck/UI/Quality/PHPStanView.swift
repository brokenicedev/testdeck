import DeckDesign
import SwiftUI
import TestDeckKit

/// Static analysis with PHPStan / Larastan: errors by file, a click opens the editor at the
/// line, and what is new or fixed since the previous analysis. Never changes files.
struct PHPStanView: View {
    @Environment(AppState.self) private var appState
    let project: Project
    let session: ProjectSession

    @State private var selection: String?
    @State private var search = ""
    @State private var onlyNew = false

    private static let generalID = "general:"
    private static let fixedID = "fixed:"

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            toolbar
            content
        }
        .padding(.horizontal, DeckMetrics.pagePadding)
        .padding(.bottom, DeckMetrics.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingS) {
                Button {
                    analyse()
                } label: {
                    Label(tr("Analyse"), systemImage: "play.fill").frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!session.hasPHPStan || config == nil || session.defaultProfile == nil || session.phpstanRun?.isActive == true)
                .help(tr("Run PHPStan on the paths of {1}: reads the code, changes nothing (⌘R)", "\(config?.file ?? "phpstan.neon")"))

                Button {
                    Task { await session.stopPHPStan() }
                } label: {
                    Label(tr("Stop"), systemImage: "stop.fill")
                }
                .buttonStyle(.deckOutline(accent: .red))
                .keyboardShortcut(".", modifiers: .command)
                .disabled(session.phpstanRun?.isActive != true)
            }
            .controlSize(.large)

            Divider().frame(height: 28)
            status
            Spacer(minLength: 0)
            if let config { configBadge(config) }
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.vertical, DeckMetrics.spacingM)
        .deckCard()
    }

    private var config: PHPStanConfig? { session.phpstanConfig }

    private func configBadge(_ config: PHPStanConfig) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(tr("Level {1}", "\(config.level ?? tr("not set"))")).font(.callout.weight(.semibold))
            Text(baselineText(config)).font(.caption).foregroundStyle(.secondary)
        }
        .help("\(config.file)\(config.paths.isEmpty ? "" : " · paths: " + config.paths.joined(separator: ", "))")
    }

    private func baselineText(_ config: PHPStanConfig) -> String {
        guard !config.baselines.isEmpty else { return tr("No baseline") }
        guard let n = config.baselineErrors else { return tr("Baseline") }
        return n == 1 ? tr("Baseline: 1 error ignored") : tr("Baseline: {1} errors ignored", "\(n)")
    }

    @ViewBuilder
    private var status: some View {
        if let run = session.phpstanRun, run.isActive {
            HStack(spacing: DeckMetrics.spacingS) {
                ProgressView().controlSize(.small)
                Text(run.phase == .queued ? tr("Waiting for the current run…") : tr("Analysing…")).font(.body.weight(.semibold))
            }
        } else if let run = session.phpstanRun, let problem = run.problem {
            Label(problem, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(2)
                .help(problem)
        } else if let current = session.currentPHPStan {
            HStack(spacing: DeckMetrics.spacingS) {
                if current.report.isClean {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(tr("No errors")).font(.body.weight(.semibold))
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(summary(current.report)).font(.body.weight(.semibold))
                }
                if let c = current.report.comparison { comparisonChips(c) }
                Text("\(current.date.formatted(.relative(presentation: .named).locale(Localization.locale)))\(current.profile.map { " · \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("Not analysed yet")).font(.body.weight(.semibold))
                Text(session.defaultProfile.map { tr("PHPStan runs with {1}", "\($0.name)") } ?? tr("Create an execution profile in Environments"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func comparisonChips(_ c: PHPStanReport.Comparison) -> some View {
        HStack(spacing: 4) {
            chip(c.newCount == 0 ? tr("No new") : tr("+{1} new", "\(c.newCount)"), tint: c.newCount == 0 ? .secondary : .red)
            if !c.fixed.isEmpty { chip(tr("{1} fixed", "\(c.fixed.count)"), tint: .green) }
        }
        .help(tr("Compared with the analysis of {1}", "\(c.previousRunAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Localization.locale)))"))
    }

    private func chip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private func summary(_ report: PHPStanReport) -> String {
        var parts: [String] = []
        let n = report.issues.count, f = report.files.count
        if n > 0 { parts.append(trCount(n, one: "{1} error", other: "{1} errors") + " " + trCount(f, one: "in {1} file", other: "in {1} files")) }
        if !report.generalErrors.isEmpty { parts.append(tr("{1} general", "\(report.generalErrors.count)")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Content

    private var report: PHPStanReport? { session.currentPHPStan?.report }

    @ViewBuilder
    private var content: some View {
        if !session.hasPHPStan {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                EmptyStateCard(symbol: "magnifyingglass.circle", tint: .secondary, title: tr("PHPStan is not installed"),
                               message: tr("On Laravel install Larastan (PHPStan with the Laravel rules), add a phpstan.neon, then rescan the project. TestDeck never runs this command on its own."))
                CommandLine("composer require --dev larastan/larastan")
            }
        } else if config == nil {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                EmptyStateCard(symbol: "doc.badge.gearshape", tint: .orange, title: tr("No phpstan.neon"),
                               message: tr("PHPStan needs a configuration with the paths to analyse and the level (0 is the most lenient, 10 the strictest). Create phpstan.neon in the project root, for example:"))
                CommandLine(Self.exampleConfig(larastan: session.report?.framework(.larastan) != nil))
            }
        } else if let report, report.isClean, report.comparison?.fixed.isEmpty ?? true {
            EmptyStateCard(symbol: "checkmark.seal", tint: .green, title: tr("No errors"),
                           message: tr("PHPStan found nothing at level {1}{2}.", "\(report.config?.level ?? config?.level ?? "?")", "\(baselineSuffix(report))"))
        } else if report == nil {
            EmptyStateCard(symbol: "magnifyingglass.circle", tint: DeckStyle.accent, title: tr("Analyse the code"),
                           message: tr("PHPStan reads the code without running it and finds bugs: wrong types, undefined methods and properties, dead code. Each analysis is compared with the previous one, so you see which errors are new."))
        } else if let report {
            HStack(alignment: .top, spacing: DeckMetrics.spacingL) {
                fileList(report).frame(width: 340)
                detail(report).frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func baselineSuffix(_ report: PHPStanReport) -> String {
        guard let n = report.config?.baselineErrors, n > 0 else { return "" }
        return " (" + trCount(n, one: "{1} known error ignored by the baseline", other: "{1} known errors ignored by the baseline") + ")"
    }

    static func exampleConfig(larastan: Bool) -> String {
        (larastan ? "includes:\n    - vendor/larastan/larastan/extension.neon\n\n" : "")
            + "parameters:\n    level: 5\n    paths:\n        - app"
    }

    private func visibleIssues(_ report: PHPStanReport) -> [StaticIssue] {
        report.issues.filter { issue in
            (!onlyNew || issue.isNew == true)
                && (search.isEmpty || issue.path.localizedCaseInsensitiveContains(search)
                    || issue.message.localizedCaseInsensitiveContains(search)
                    || (issue.identifier?.localizedCaseInsensitiveContains(search) ?? false))
        }
    }

    private func fileList(_ report: PHPStanReport) -> some View {
        let issues = visibleIssues(report)
        let byFile = Dictionary(grouping: issues, by: \.path)
        let files = byFile.keys.sorted()
        let fixed = report.comparison?.fixed ?? []
        return VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack {
                FilterField(tr("Filter files, messages, identifiers"), text: $search)
                if report.comparison != nil {
                    Toggle(tr("New only"), isOn: $onlyNew).toggleStyle(.checkbox)
                }
            }
            List(selection: $selection) {
                if !report.generalErrors.isEmpty {
                    Section(tr("General")) {
                        Label(trCount(report.generalErrors.count, one: "{1} error not tied to a file", other: "{1} errors not tied to a file"),
                              systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .tag(Self.generalID)
                    }
                }
                Section(files.count == 1 ? tr("1 file") : tr("{1} files", "\(files.count)")) {
                    ForEach(files, id: \.self) { path in
                        PHPStanFileRow(path: path, issues: byFile[path] ?? []).tag(path)
                    }
                }
                if !fixed.isEmpty, !onlyNew {
                    Section(tr("Since the previous analysis")) {
                        Label(trCount(fixed.count, one: "{1} error fixed", other: "{1} errors fixed"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .tag(Self.fixedID)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .deckCard()
            .overlay { if files.isEmpty, !search.isEmpty || onlyNew { ContentUnavailableView.search } }
        }
        .onAppear { if selection == nil { selection = files.first ?? (report.generalErrors.isEmpty ? nil : Self.generalID) } }
        .onChange(of: report.issues) { _, new in
            if let s = selection, s != Self.generalID, s != Self.fixedID, !new.contains(where: { $0.path == s }) {
                selection = new.first?.path
            }
        }
    }

    @ViewBuilder
    private func detail(_ report: PHPStanReport) -> some View {
        if selection == Self.generalID {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                Text(tr("Errors not tied to a file")).font(.headline)
                ForEach(Array(report.generalErrors.enumerated()), id: \.offset) { _, e in
                    NoticeBanner(tone: .error, message: e)
                }
                Spacer()
            }
        } else if selection == Self.fixedID, let fixed = report.comparison?.fixed {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                Text(tr("Fixed since the previous analysis")).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
                        ForEach(fixed) { issue in
                            IssueCard(issue: issue, showPath: true) { open(issue) }
                        }
                    }
                }
            }
        } else if let selection, case let issues = visibleIssues(report).filter({ $0.path == selection }), !issues.isEmpty {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                QualityFileHeader(path: selection, line: issues.first?.line, session: session)
                ScrollView {
                    VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
                        ForEach(issues) { issue in
                            IssueCard(issue: issue, showPath: false) { open(issue) }
                        }
                    }
                }
            }
        } else {
            EmptyStateCard(symbol: "doc.text.magnifyingglass", tint: .secondary, title: tr("Select a file"),
                           message: tr("Its errors appear here; click a line number to open the editor there."))
        }
    }

    // MARK: Actions

    private func open(_ issue: StaticIssue) {
        let url = session.root.appendingPathComponent(issue.path)
        Task {
            do { try await ExternalApps.openFile(url, line: issue.line) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func analyse() {
        Task {
            do { try await session.runPHPStan() }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }
}

private struct PHPStanFileRow: View {
    let path: String
    let issues: [StaticIssue]

    var body: some View {
        let newCount = issues.filter { $0.isNew == true }.count
        HStack(spacing: DeckMetrics.spacingS) {
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).lineLimit(1)
                Text((path as NSString).deletingLastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            if newCount > 0 {
                Text("+\(newCount)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .help(tr("{1} new since the previous analysis", "\(newCount)"))
            }
            Text("\(issues.count)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.orange.opacity(0.15), in: Capsule())
        }
    }
}

private struct IssueCard: View {
    let issue: StaticIssue
    let showPath: Bool
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingM) {
            Button(action: open) {
                Text(issue.line.map { "\($0)" } ?? "—")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 36, alignment: .trailing)
            }
            .buttonStyle(.link)
            .help(issue.line.map { tr("Open at line {1}", "\($0)") } ?? tr("Open the file"))

            VStack(alignment: .leading, spacing: 4) {
                if showPath {
                    Text(issue.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text(issue.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let id = issue.identifier {
                        Text(id)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if issue.isNew == true {
                        Text("NEW").font(.caption2.weight(.bold)).foregroundStyle(.red)
                    }
                    if !issue.ignorable {
                        Text(tr("Cannot be ignored")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .help(tr("A baseline or ignoreErrors cannot hide this error (e.g. a syntax error)"))
                    }
                }
                if let tip = issue.tip {
                    Text(tip).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let id = issue.identifier, let url = URL(string: "https://phpstan.org/error-identifiers/\(id)") {
                Link(destination: url) { Image(systemName: "questionmark.circle") }
                    .help(tr("What {1} means (phpstan.org)", "\(id)"))
            }
        }
        .padding(DeckMetrics.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
