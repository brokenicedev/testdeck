import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Inspector of the Test Explorer: details of the selected test (status, location, data sets,
/// message, expected / actual diff, navigable stack), or a summary of the selected group.
struct TestInspectorView: View {
    let project: Project
    let session: ProjectSession
    let node: TestTreeNode?
    let onSelect: (String) -> Void
    let onRun: (RunScope) -> Void

    var body: some View {
        Group {
            if let node {
                ScrollView {
                    VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
                        if let test = node.test {
                            TestDetail(project: project, session: session, test: test, onRun: onRun)
                        } else {
                            GroupDetail(session: session, node: node, onSelect: onSelect, onRun: onRun)
                        }
                    }
                    .padding(DeckMetrics.spacingL)
                }
            } else {
                ContentUnavailableView {
                    Label(tr("Select a test"), systemImage: "sidebar.right")
                } description: {
                    Text(tr("Details, errors and stack traces of the selected test appear here."))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Test

private struct TestDetail: View {
    let project: Project
    let session: ProjectSession
    let test: DiscoveredTest
    let onRun: (RunScope) -> Void
    @State private var selectedCase: String?

    private var outcomes: [TestOutcome] { session.board.outcomes[test.id] ?? [] }
    private var status: TestStatus { session.board[test.id] }
    /// The case shown in detail: the chosen data set, else the first failing one, else the first.
    private var current: TestOutcome? {
        outcomes.first { $0.id == selectedCase }
            ?? outcomes.first { $0.status.isFailure || $0.status == .risky }
            ?? outcomes.first
    }

    var body: some View {
        header
        location
        if outcomes.isEmpty {
            NoticeBanner(tone: .info, message: status == .queued || status == .running
                         ? tr("Running…") : tr("Not run yet in this session. Run it to see its result here."))
        } else {
            if outcomes.count > 1 { datasets }
            if let current { OutcomeDetail(project: project, session: session, outcome: current) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack(alignment: .top, spacing: DeckMetrics.spacingS) {
                RunStatusIcon(RunStatus(rawValue: status.rawValue) ?? .notRun, size: 20)
                Text(test.name)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                HeaderBadge(RunStatus(rawValue: status.rawValue)?.label ?? status.rawValue, systemImage: "circle.fill",
                            tint: RunStatus(rawValue: status.rawValue)?.color)
                if let ms = current?.durationMs { HeaderBadge(Self.format(ms), systemImage: "clock") }
                if let n = current?.assertions { HeaderBadge(trCount(n, one: "{1} assertion", other: "{1} assertions"), systemImage: "checkmark.seal") }
                Spacer()
                Button {
                    onRun(.tests([test]))
                } label: {
                    Label(tr("Run"), systemImage: "play.fill")
                }
                .buttonStyle(.deckOutline(accent: .green, compact: true))
                .disabled(session.isRunning || session.defaultProfile == nil)
            }
        }
    }

    private var location: some View {
        SectionCard(tr("Location")) {
            Button {
                open(test.file, line: test.line)
            } label: {
                HStack {
                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                    Text("\(test.file):\(test.line)")
                        .font(.callout.monospaced())
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer()
                    Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help(tr("Open in {1}", "\(ExternalApps.preferredEditor?.name ?? tr("the editor"))"))
            .detailRow()
            if let cls = test.className {
                InfoRow(title: tr("Class"), value: cls, monospaced: true)
            }
            if !test.describePath.isEmpty {
                InfoRow(title: tr("Describe"), value: test.describePath.joined(separator: " → "))
            }
            if !test.groups.isEmpty {
                InfoRow(title: tr("Groups"), value: test.groups.joined(separator: ", "))
            }
        }
    }

    private var datasets: some View {
        SectionCard(tr("Data sets")) {
            ForEach(outcomes) { o in
                Button {
                    selectedCase = o.id
                } label: {
                    HStack {
                        RunStatusIcon(RunStatus(rawValue: o.status.rawValue) ?? .notRun)
                        Text(o.dataset ?? "default")
                            .font(.callout.monospaced())
                            .lineLimit(1)
                        Spacer()
                        if let ms = o.durationMs { Text(Self.format(ms)).font(.caption).foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, DeckMetrics.rowPaddingH)
                .padding(.vertical, 6)
                .background(o.id == current?.id ? DeckStyle.accent.opacity(0.12) : .clear)
            }
        }
    }

    private func open(_ file: String, line: Int?) {
        Task { try? await ExternalApps.openFile(project.url.appendingPathComponent(file), line: line) }
    }

    static func format(_ ms: Double) -> String {
        ms >= 1000 ? String(format: "%.2f s", ms / 1000) : String(format: "%.0f ms", ms)
    }
}

/// Message, diff and stack of one executed case.
private struct OutcomeDetail: View {
    let project: Project
    let session: ProjectSession
    let outcome: TestOutcome
    @State private var diffMode: DiffMode = .diff
    @State private var showVendorFrames = false
    @State private var copied: String?

    enum DiffMode: String, CaseIterable {
        case diff = "Diff", expected = "Expected", actual = "Actual"
        var title: String {
            switch self {
            case .diff: tr("Diff")
            case .expected: tr("Expected")
            case .actual: tr("Actual")
            }
        }
    }

    private var frames: [StackFrame] {
        StackTrace.frames(in: outcome.details ?? "", paths: session.pathMapper, localRoot: project.url)
    }

    var body: some View {
        if let message = outcome.message, !message.isEmpty {
            SectionCard(outcome.status == .skipped || outcome.status == .incomplete ? tr("Reason") : tr("Message")) {
                copyButton("message", message)
            } content: {
                Text(message)
                    .font(.callout.monospaced())
                    .foregroundStyle(outcome.status.isFailure ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DeckMetrics.rowPaddingH)
                    .padding(.vertical, DeckMetrics.spacingS)
                if let type = outcome.failureType {
                    Text(type)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DeckMetrics.rowPaddingH)
                        .padding(.bottom, DeckMetrics.spacingS)
                }
            }
        }
        if let expected = outcome.expected, let actual = outcome.actual {
            comparison(expected: expected, actual: actual)
        }
        if !frames.isEmpty {
            stack
        }
        HStack(spacing: DeckMetrics.spacingS) {
            Button(copied == "markdown" ? tr("Copied") : tr("Copy as Markdown")) {
                copy(outcome.markdown(projectName: project.name), tag: "markdown")
            }
            if let details = outcome.details, !details.isEmpty {
                Button(copied == "stack" ? tr("Copied") : tr("Copy Stack")) { copy(details, tag: "stack") }
            }
        }
        .buttonStyle(.deckOutline(compact: true))
    }

    // MARK: Expected / actual

    private func comparison(expected: String, actual: String) -> some View {
        let json = TextDiff.normalizedJSON(expected: expected, actual: actual)
        let (e, a) = json ?? (expected, actual)
        return SectionCard(json == nil ? tr("Expected vs actual") : tr("Expected vs actual (JSON)")) {
            Picker(tr("View"), selection: $diffMode) {
                ForEach(DiffMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        } content: {
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    switch diffMode {
                    case .diff:
                        ForEach(TextDiff.lines(expected: e, actual: a)) { line in
                            DiffLineView(line: line)
                        }
                    case .expected:
                        Text(e).textSelection(.enabled).padding(.horizontal, DeckMetrics.spacingS)
                    case .actual:
                        Text(a).textSelection(.enabled).padding(.horizontal, DeckMetrics.spacingS)
                    }
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(.vertical, DeckMetrics.spacingS)
            }
            if diffMode == .diff {
                HStack(spacing: DeckMetrics.spacingM) {
                    Label("expected", systemImage: "minus").foregroundStyle(.red)
                    Label("actual", systemImage: "plus").foregroundStyle(.green)
                }
                .font(.caption)
                .padding(.horizontal, DeckMetrics.rowPaddingH)
                .padding(.bottom, DeckMetrics.spacingS)
            }
        }
    }

    // MARK: Stack

    private var stack: some View {
        let all = frames
        let hidden = all.filter { !$0.isProjectCode }.count
        let shown = showVendorFrames ? all : all.filter(\.isProjectCode)
        return SectionCard(tr("Stack trace")) {
            if hidden > 0 {
                Toggle(tr("Vendor ({1})", "\(hidden)"), isOn: $showVendorFrames)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
        } content: {
            if shown.isEmpty {
                Text(tr("Only vendor frames: enable Vendor to see them."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .detailRow()
            }
            ForEach(shown) { frame in
                Button {
                    if let file = frame.localFile {
                        Task { try? await ExternalApps.openFile(file, line: frame.line) }
                    }
                } label: {
                    HStack(spacing: DeckMetrics.spacingS) {
                        Image(systemName: frame.isProjectCode ? "chevron.right.circle.fill" : "shippingbox")
                            .foregroundStyle(frame.isProjectCode ? DeckStyle.accent : Color.secondary)
                            .font(.caption)
                        Text("\(frame.displayPath):\(frame.line)")
                            .font(.caption.monospaced())
                            .fontWeight(frame.isProjectCode ? .semibold : .regular)
                            .foregroundStyle(frame.isProjectCode ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(frame.localFile == nil)
                .help(frame.localFile == nil ? tr("{1} is not available on this Mac", "\(frame.reportedPath)") : tr("Open at line {1}", "\(frame.line)"))
                .detailRow()
            }
        }
    }

    // MARK: Helpers

    private func copyButton(_ tag: String, _ text: String) -> some View {
        Button {
            copy(text, tag: tag)
        } label: {
            Image(systemName: copied == tag ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.deckIcon())
        .help(tr("Copy"))
    }

    private func copy(_ text: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = tag
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == tag { copied = nil }
        }
    }
}

private struct DiffLineView: View {
    let line: TextDiff.Line

    var body: some View {
        HStack(spacing: 6) {
            Text(prefix).foregroundStyle(color).frame(width: 10)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .same ? Color.secondary : Color.primary)
                .textSelection(.enabled)
        }
        .padding(.horizontal, DeckMetrics.spacingS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(line.kind == .same ? 0 : 0.14))
    }

    private var prefix: String {
        switch line.kind {
        case .same: " "
        case .removed: "−"
        case .added: "+"
        }
    }

    private var color: Color {
        switch line.kind {
        case .same: .clear
        case .removed: .red
        case .added: .green
        }
    }
}

// MARK: - Group

private struct GroupDetail: View {
    let session: ProjectSession
    let node: TestTreeNode
    let onSelect: (String) -> Void
    let onRun: (RunScope) -> Void

    var body: some View {
        let tests = node.tests
        let statuses = tests.map { session.board[$0.id] }
        let failing = tests.filter { session.board[$0.id].isFailure || session.board[$0.id] == .risky }
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            Text(node.name).font(.title3.weight(.semibold))
            if let file = node.file ?? node.folderPath {
                Text(file).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            HStack(spacing: 6) {
                CountPill(statuses.filter { $0 == .passed }.count, "passed", systemImage: "checkmark", color: .green)
                CountPill(statuses.filter(\.isFailure).count, "failed", systemImage: "xmark", color: .red)
                CountPill(statuses.filter { $0 == .notRun }.count, tr("not run"), systemImage: "circle", color: .gray)
                Spacer()
                Button {
                    onRun(node.runScope)
                } label: {
                    Label(tr("Run {1}", "\(tests.count)"), systemImage: "play.fill")
                }
                .buttonStyle(.deckOutline(accent: .green, compact: true))
                .disabled(session.isRunning || session.defaultProfile == nil)
            }
        }
        if !failing.isEmpty {
            SectionCard(tr("Failing tests")) {
                ForEach(failing) { test in
                    Button {
                        if let id = nodeID(for: test) { onSelect(id) }
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            RunStatusIcon(RunStatus(rawValue: session.board[test.id].rawValue) ?? .failed)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(test.name).lineLimit(1)
                                if let message = session.board.outcomes[test.id]?.first(where: { $0.status.isFailure || $0.status == .risky })?.message {
                                    Text(message.split(separator: "\n").first.map(String.init) ?? "")
                                        .font(.caption)
                                        .foregroundStyle(.red.opacity(0.9))
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .detailRow()
                }
            }
        }
    }

    /// Tree id of a test below this node (same format as TestTreeBuilder's leaves).
    private func nodeID(for test: DiscoveredTest) -> String? {
        func find(_ n: TestTreeNode) -> String? {
            if n.test?.id == test.id { return n.id }
            for c in n.children ?? [] { if let id = find(c) { return id } }
            return nil
        }
        return find(node)
    }
}
