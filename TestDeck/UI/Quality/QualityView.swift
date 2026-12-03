import DeckDesign
import SwiftUI
import TestDeckKit

/// Code quality: style with Pint and static analysis with PHPStan, one tab each.
struct QualityView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case style, analysis
        var id: String { rawValue }
        var title: String {
            switch self {
            case .style: tr("Code Style · Pint")
            case .analysis: tr("Static Analysis · PHPStan")
            }
        }
    }

    let project: Project
    let session: ProjectSession
    @AppStorage("quality.tab") private var stored = Tab.style.rawValue

    /// The stored tab, unless only the other tool is installed.
    private var tab: Tab {
        let t = Tab(rawValue: stored) ?? .style
        if t == .style, !session.hasPint, session.hasPHPStan { return .analysis }
        if t == .analysis, !session.hasPHPStan, session.hasPint { return .style }
        return t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            Picker(tr("Tool"), selection: Binding(get: { tab }, set: { stored = $0.rawValue })) {
                ForEach(Tab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, DeckMetrics.pagePadding)
            switch tab {
            case .style: PintView(project: project, session: session)
            case .analysis: PHPStanView(project: project, session: session)
            }
        }
    }
}

/// Code style with Laravel Pint: the check never changes files; fixes are applied only after
/// a confirmation that shows exactly what changes.
struct PintView: View {
    @Environment(AppState.self) private var appState
    let project: Project
    let session: ProjectSession

    @State private var selection: String?
    @State private var search = ""
    @State private var onlyDirty = false
    @State private var confirmFix: FixRequest?

    struct FixRequest: Identifiable {
        let id = UUID()
        let files: [StyleIssue]
        let all: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            toolbar
            content
        }
        .padding(.horizontal, DeckMetrics.pagePadding)
        .padding(.bottom, DeckMetrics.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $confirmFix) { request in
            FixConfirmationSheet(request: request) {
                confirmFix = nil
                fix(request)
            } onCancel: { confirmFix = nil }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingS) {
                Button {
                    check()
                } label: {
                    Label(tr("Check Style"), systemImage: "play.fill").frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!session.hasPint || session.defaultProfile == nil || session.pintRun?.isActive == true)
                .help(tr("Run Pint in test mode: lists the files to fix, changes nothing (⌘R)"))

                Button {
                    if let issues = session.currentPintCheck?.report.files { confirmFix = FixRequest(files: issues, all: true) }
                } label: {
                    Label(tr("Fix All…"), systemImage: "wand.and.stars")
                }
                .buttonStyle(.deckOutline(accent: .orange))
                .disabled(issues.isEmpty || session.pintRun?.isActive == true)
                .help(tr("Rewrite every file listed, after a confirmation"))

                Button {
                    Task { await session.stopPint() }
                } label: {
                    Label(tr("Stop"), systemImage: "stop.fill")
                }
                .buttonStyle(.deckOutline(accent: .red))
                .keyboardShortcut(".", modifiers: .command)
                .disabled(session.pintRun?.isActive != true)

                if session.isGitRepository {
                    Toggle(tr("Uncommitted only"), isOn: $onlyDirty)
                        .toggleStyle(.checkbox)
                        .help(tr("Check only the files with uncommitted changes (pint --dirty)"))
                }
            }
            .controlSize(.large)

            Divider().frame(height: 28)
            status
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.vertical, DeckMetrics.spacingM)
        .deckCard()
    }

    @ViewBuilder
    private var status: some View {
        if let run = session.pintRun, run.isActive {
            HStack(spacing: DeckMetrics.spacingS) {
                ProgressView().controlSize(.small)
                Text(run.phase == .queued ? tr("Waiting for the current run…") : (run.mode == .check ? tr("Checking style…") : tr("Fixing {1}…", "\(run.files.isEmpty ? tr("files") : "\(run.files.count) files")")))
                    .font(.body.weight(.semibold))
            }
        } else if let run = session.pintRun, let problem = run.problem {
            Label(problem, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(2)
                .help(problem)
        } else if let check = session.currentPintCheck {
            HStack(spacing: DeckMetrics.spacingS) {
                if check.report.isClean {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(tr("Code style OK")).font(.body.weight(.semibold))
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(summary(check.report)).font(.body.weight(.semibold))
                }
                Text("\(check.date.formatted(.relative(presentation: .named).locale(Localization.locale)))\(check.profile.map { " · \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("Not checked yet")).font(.body.weight(.semibold))
                Text(session.defaultProfile.map { tr("Pint runs with {1}", "\($0.name)") } ?? tr("Create an execution profile in Environments"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ report: PintReport) -> String {
        var parts: [String] = []
        if !report.files.isEmpty { parts.append(report.files.count == 1 ? tr("1 file to fix") : tr("{1} files to fix", "\(report.files.count)")) }
        if !report.errors.isEmpty { parts.append(report.errors.count == 1 ? tr("1 file with errors") : tr("{1} files with errors", "\(report.errors.count)")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Content

    private var issues: [StyleIssue] { session.currentPintCheck?.report.files ?? [] }
    private var errors: [StyleError] { session.currentPintCheck?.report.errors ?? [] }

    @ViewBuilder
    private var content: some View {
        if !session.hasPint {
            notInstalled
        } else if let check = session.currentPintCheck, check.report.isClean {
            EmptyStateCard(symbol: "checkmark.seal", tint: .green, title: tr("Code style OK"),
                           message: tr("Pint found nothing to fix{1}.", "\(session.currentPintCheck.map { " (\($0.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Localization.locale))))" } ?? "")"))
        } else if session.currentPintCheck == nil {
            EmptyStateCard(symbol: "paintbrush.pointed", tint: DeckStyle.accent, title: tr("Check the code style"),
                           message: tr("Pint lists the files whose style differs from the project's rules (pint.json or the Laravel preset) and shows the change for each one. Checking never modifies files."))
        } else {
            HStack(alignment: .top, spacing: DeckMetrics.spacingL) {
                fileList.frame(width: 340)
                detail.frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var notInstalled: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            EmptyStateCard(symbol: "paintbrush.pointed", tint: .secondary, title: tr("Laravel Pint is not installed"),
                           message: tr("Install it as a development dependency, then rescan the project. TestDeck never runs this command on its own."))
            CommandLine("composer require laravel/pint --dev")
        }
    }

    private var filteredIssues: [StyleIssue] {
        search.isEmpty ? issues : issues.filter { $0.path.localizedCaseInsensitiveContains(search) || $0.fixers.contains { $0.contains(search) } }
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            FilterField(tr("Filter files or rules"), text: $search)
            List(selection: $selection) {
                if !errors.isEmpty {
                    Section(tr("Could not be checked")) {
                        ForEach(errors) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                Label((e.path as NSString).lastPathComponent, systemImage: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                Text(e.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .tag("error:" + e.path)
                        }
                    }
                }
                Section(issues.count == 1 ? tr("1 file to fix") : tr("{1} files to fix", "\(issues.count)")) {
                    ForEach(filteredIssues) { issue in
                        StyleIssueRow(issue: issue).tag(issue.path)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .deckCard()
        }
        .onAppear { if selection == nil { selection = issues.first?.path ?? errors.first.map { "error:" + $0.path } } }
        .onChange(of: issues) { _, new in
            if let s = selection, !s.hasPrefix("error:"), !new.contains(where: { $0.path == s }) { selection = new.first?.path }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let selection, selection.hasPrefix("error:"), let e = errors.first(where: { "error:" + $0.path == selection }) {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                fileHeader(e.path, line: nil)
                NoticeBanner(tone: .error, message: e.message)
                Spacer()
            }
        } else if let issue = issues.first(where: { $0.path == selection }) {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                fileHeader(issue.path, line: issue.diff.flatMap(UnifiedDiff.firstChangedLine))
                RuleChips(rules: issue.fixers)
                if let diff = issue.diff {
                    DiffTextView(diff: diff)
                } else {
                    Text(tr("No diff available for this file.")).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    Spacer()
                    Button {
                        confirmFix = FixRequest(files: [issue], all: false)
                    } label: {
                        Label(tr("Fix This File…"), systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.deckOutline(accent: .orange))
                    .disabled(session.pintRun?.isActive == true)
                }
            }
        } else {
            EmptyStateCard(symbol: "doc.text.magnifyingglass", tint: .secondary, title: tr("Select a file"),
                           message: tr("The change Pint would make appears here."))
        }
    }

    private func fileHeader(_ path: String, line: Int?) -> some View {
        QualityFileHeader(path: path, line: line, session: session)
    }

    // MARK: Actions

    private func check() {
        Task {
            do { try await session.runPint(.check, dirty: onlyDirty) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func fix(_ request: FixRequest) {
        Task {
            do { try await session.runPint(.fix, files: request.all && !onlyDirty ? [] : request.files.map(\.path)) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }
}

private struct StyleIssueRow: View {
    let issue: StyleIssue

    var body: some View {
        let stats = issue.diff.map(UnifiedDiff.stats)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text((issue.path as NSString).lastPathComponent).lineLimit(1)
                Spacer(minLength: 4)
                if let stats {
                    Text("+\(stats.added)").font(.caption.monospacedDigit()).foregroundStyle(.green)
                    Text("−\(stats.removed)").font(.caption.monospacedDigit()).foregroundStyle(.red)
                }
            }
            Text((issue.path as NSString).deletingLastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Text(issue.fixers.count == 1 ? tr("1 rule") : tr("{1} rules", "\(issue.fixers.count)"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

/// PHP CS Fixer rule names as small chips.
private struct RuleChips: View {
    let rules: [String]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(rules, id: \.self) { rule in
                Text(rule.replacingOccurrences(of: "_", with: " "))
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.12), in: Capsule())
                    .help(rule)
            }
        }
    }
}

/// Wrapping row of views.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0; var y: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let y = rows[rows.count - 1].y + rows[rows.count - 1].height + spacing
                rows.append(Row(y: y))
            }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.items.isEmpty }
    }
}

/// A unified diff with line numbers, removed lines in red and added lines in green.
struct DiffTextView: View {
    let diff: String

    var body: some View {
        let lines = UnifiedDiff.lines(diff)
        let mono = Font.system(.callout, design: .monospaced)
        GeometryReader { geo in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        HStack(spacing: 0) {
                            Text(line.oldLine.map(String.init) ?? "")
                                .font(mono)
                                .foregroundStyle(.tertiary)
                                .frame(width: 40, alignment: .trailing)
                            Text(line.newLine.map(String.init) ?? "")
                                .font(mono)
                                .foregroundStyle(.tertiary)
                                .frame(width: 40, alignment: .trailing)
                            Text(marker(line.kind))
                                .font(mono)
                                .foregroundStyle(markerColor(line.kind))
                                .frame(width: 24)
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(mono)
                                .foregroundStyle(line.kind == .hunk ? Color.secondary : Color.primary)
                                .fixedSize()
                        }
                        .padding(.vertical, 1)
                        .padding(.trailing, DeckMetrics.spacingL)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(background(line.kind))
                    }
                }
                .padding(.vertical, DeckMetrics.spacingS)
                // Rows as wide as the view (or the longest line): full-width colored rows.
                .frame(minWidth: geo.size.width, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .frame(maxHeight: .infinity)
        .deckCard()
    }

    private func markerColor(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: .green
        case .removed: .red
        default: .secondary
        }
    }

    private func marker(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        default: ""
        }
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.14)
        case .removed: .red.opacity(0.14)
        case .hunk: .secondary.opacity(0.08)
        case .context: .clear
        }
    }
}

/// Confirmation before Pint rewrites files.
private struct FixConfirmationSheet: View {
    let request: PintView.FixRequest
    let onFix: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            Label(request.files.count == 1 ? tr("Fix {1}?", "\((request.files[0].path as NSString).lastPathComponent)") : tr("Fix {1} files?", "\(request.files.count)"),
                  systemImage: "wand.and.stars")
                .font(.title3.weight(.semibold))
            Text(tr("Pint rewrites these files with the changes shown in the Quality page. The code's behaviour does not change, only its formatting. To review or undo the changes later, commit or stash your work first."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(request.files) { file in
                HStack {
                    Text(file.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let stats = file.diff.map(UnifiedDiff.stats) {
                        Text("+\(stats.added) −\(stats.removed)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 280)
            .deckCard()
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(request.files.count == 1 ? tr("Fix File") : tr("Fix {1} Files", "\(request.files.count)"), action: onFix)
                    .keyboardShortcut(.defaultAction)
                    .tint(.orange)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(DeckMetrics.spacingXL)
        .frame(width: 560)
    }
}

/// Icon, title and message in a card.
struct EmptyStateCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String

    var body: some View {
        // No fixedSize / Spacer here: a wrapping text with a flexible width inside a flexible
        // card made SwiftUI's layout oscillate forever (blank window).
        HStack(alignment: .top, spacing: DeckMetrics.spacingL) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DeckMetrics.spacingL)
        .deckCard()
    }
}

/// A command to copy into a terminal (never run by TestDeck).
struct CommandLine: View {
    let command: String
    init(_ command: String) { self.command = command }

    var body: some View {
        HStack {
            Text(command).font(.callout.monospaced()).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.deckIcon())
            .help(tr("Copy"))
        }
        .padding(.horizontal, DeckMetrics.spacingM)
        .padding(.vertical, DeckMetrics.spacingS)
        .deckCard()
    }
}

/// File name, folder and "Open in Editor" (at `line`).
struct QualityFileHeader: View {
    @Environment(AppState.self) private var appState
    let path: String
    let line: Int?
    let session: ProjectSession

    var body: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).font(.headline)
                Text((path as NSString).deletingLastPathComponent)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                let url = session.root.appendingPathComponent(path)
                Task {
                    do { try await ExternalApps.openFile(url, line: line) }
                    catch { appState.show(.error, error.localizedDescription) }
                }
            } label: {
                Label(tr("Open in Editor"), systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.deckOutline())
            .help(line.map { tr("Open at line {1}", "\($0)") } ?? tr("Open the file"))
        }
    }
}
