import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Test Explorer: run bar, filters, the test tree (suite → folders → file → class / describe →
/// test) with live statuses, and the console below. Runs use the default execution profile.
struct TestExplorerView: View {
    let project: Project
    let session: ProjectSession
    /// Opens the Configuration Wizard (owned by the project page).
    var onOpenWizard: () -> Void = {}
    @Environment(AppState.self) private var appState

    @State private var search = ""
    @State private var suiteFilter = ""
    @State private var groupFilter = ""
    @State private var statusFilter: StatusFilter = .all
    @AppStorage("explorerSort") private var sort: TestTreeSort = .source
    @State private var expanded: Set<String> = []
    @State private var didSetInitialExpansion = false
    @State private var selection: Set<String> = []
    @AppStorage("explorerInspectorVisible") private var showInspector = true
    @State private var newConfiguration: RunConfiguration?
    @AppStorage("explorerCollectCoverage") private var collectCoverage = false

    enum StatusFilter: String, CaseIterable {
        case all, failed, passed, skipped, notRun

        var label: String {
            switch self {
            case .all: "All"
            case .failed: "Failed"
            case .passed: "Passed"
            case .skipped: "Skipped / incomplete"
            case .notRun: "Not run"
            }
        }

        func matches(_ status: TestStatus) -> Bool {
            switch self {
            case .all: true
            case .failed: status.isFailure || status == .risky
            case .passed: status == .passed
            case .skipped: status == .skipped || status == .incomplete
            case .notRun: status == .notRun || status == .cancelled
            }
        }
    }

    var body: some View {
        VStack(spacing: DeckMetrics.spacingM) {
            RunBar(session: session, selectionCount: selection.count, collectCoverage: $collectCoverage,
                   onRun: { start(selectedScope) },
                   onRunConfiguration: { c in
                       Task {
                           do { try await session.run(configuration: c) }
                           catch { appState.show(.error, error.localizedDescription) }
                       }
                   },
                   onSaveSelection: { saveSelectionAsConfiguration() },
                   onRunFailed: { start(.tests(session.failedTests)) },
                   onStop: { Task { await session.stop() } })
            if session.isWatching {
                WatchStatusLine(session: session, onRunAll: { start(.all) })
            }
            filterRow
            content
        }
        .padding(.horizontal, DeckMetrics.pagePadding)
        .padding(.bottom, DeckMetrics.spacingM)
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ConsolePanel(session: session)
        }
        .inspector(isPresented: $showInspector) {
            TestInspectorView(project: project, session: session, node: selectedNode,
                              onSelect: { id in selection = [id]; revealParents(of: id) },
                              onRun: { start($0) })
                .inspectorColumnWidth(min: 300, ideal: 380, max: 640)
        }
        .sheet(item: $newConfiguration) { c in
            ConfigurationEditorSheet(configuration: c, session: session)
        }
    }

    // MARK: Running

    private func start(_ scope: RunScope, confirmed: Bool = false) {
        Task {
            do { try await session.run(scope, coverage: collectCoverage, confirmed: confirmed) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func saveSelectionAsConfiguration() {
        let scope = selectedScope
        newConfiguration = RunConfiguration(projectId: session.projectID, name: scope == .all ? "All tests" : scope.title,
                                            steps: [.init(scope: scope)])
    }

    /// The single selected node shown by the inspector.
    private var selectedNode: TestTreeNode? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return Self.index(nodes)[id]
    }

    /// Expands the ancestors of a node so it is visible after being selected from the inspector.
    private func revealParents(of id: String) {
        func path(_ list: [TestTreeNode], _ trail: [String]) -> [String]? {
            for n in list {
                if n.id == id { return trail }
                if let found = path(n.children ?? [], trail + [n.id]) { return found }
            }
            return nil
        }
        expanded.formUnion(path(nodes, []) ?? [])
    }

    /// Selection, or everything when nothing is selected.
    private var selectedScope: RunScope {
        let index = Self.index(nodes)
        let selected = selection.compactMap { index[$0] }
        return selected.isEmpty ? .all : TestTreeNode.runScope(for: selected)
    }

    // MARK: Filters

    private var filterRow: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            FilterField("Search tests", text: $search, maxWidth: 300)
            if let catalog = session.catalog, catalog.suites.count > 1 {
                FilterMenu("Suite", systemImage: "square.stack.3d.up", selection: $suiteFilter,
                           options: [("", "All suites")] + catalog.suites.map { ($0.name, $0.name) }, defaultValue: "")
            }
            if let groups = session.catalog?.allGroups, !groups.isEmpty {
                FilterMenu("Group", systemImage: "tag", selection: $groupFilter,
                           options: [("", "All groups")] + groups.map { ($0, $0) }, defaultValue: "")
            }
            if !session.board.isEmpty {
                FilterMenu("Status", systemImage: "line.3.horizontal.decrease.circle", selection: $statusFilter,
                           options: StatusFilter.allCases.map { ($0, $0.label) }, defaultValue: .all)
            }
            FilterMenu("Sort", systemImage: "arrow.up.arrow.down", selection: $sort,
                       options: [(.source, "Source order"), (.name, "Name")], defaultValue: .source)
            Spacer(minLength: DeckMetrics.spacingM)
            if let catalog = session.catalog, catalog.testCount > 0 {
                Text(summary(catalog))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button { expanded = allContainerIDs } label: { Image(systemName: "rectangle.expand.vertical") }
                    .buttonStyle(.deckIcon())
                    .help("Expand all")
                Button { expanded = [] } label: { Image(systemName: "rectangle.compress.vertical") }
                    .buttonStyle(.deckIcon())
                    .help("Collapse all")
            }
            Button { showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(.deckIcon(accent: showInspector ? DeckStyle.accent : .secondary))
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showInspector ? "Hide details (⌥⌘I)" : "Show details (⌥⌘I)")
        }
    }

    private func summary(_ catalog: TestCatalog) -> String {
        let shown = nodes.reduce(0) { $0 + $1.testCount }
        let runner = catalog.runner.map { $0 == .pest ? "Pest" : "PHPUnit" } ?? ""
        if shown == catalog.testCount { return "\(catalog.testCount) tests · \(catalog.fileCount) files · \(runner)" }
        return "\(shown) of \(catalog.testCount) tests · \(runner)"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let catalog = session.catalog {
            if catalog.runner == nil {
                emptyCard {
                    ContentUnavailableView {
                        Label("No PHP test framework", systemImage: "testtube.2")
                    } description: {
                        Text("Install PHPUnit or Pest: the wizard shows the commands before running them.")
                    } actions: {
                        Button {
                            onOpenWizard()
                        } label: {
                            Label("Set Up Testing…", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if catalog.testCount == 0 {
                emptyCard {
                    ContentUnavailableView {
                        Label("No tests found", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("No test files in \(catalog.suites.flatMap(\.roots).joined(separator: ", ")). Files must end with the suite's suffix (Test.php by default).")
                    }
                }
            } else if nodes.isEmpty {
                emptyCard { ContentUnavailableView.search(text: search) }
            } else {
                tree(catalog)
            }
        } else {
            emptyCard { ProgressView("Discovering tests…") }
        }
    }

    private func emptyCard(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .deckCard()
    }

    private var nodes: [TestTreeNode] {
        guard let catalog = session.catalog else { return [] }
        let filteredCatalog = suiteFilter.isEmpty ? catalog
            : TestCatalog(runner: catalog.runner, suites: catalog.suites.filter { $0.name == suiteFilter }, unreadableFiles: [])
        let board = session.board
        return TestTreeBuilder.build(filteredCatalog, sort: sort) { test in
            statusFilter.matches(board[test.id])
                && (groupFilter.isEmpty || test.groups.contains(groupFilter))
                && (search.isEmpty || test.name.matchesFilter(search) || test.file.matchesFilter(search)
                    || (test.className?.matchesFilter(search) ?? false)
                    || test.describePath.contains { $0.matchesFilter(search) })
        }
    }

    private func tree(_ catalog: TestCatalog) -> some View {
        let nodes = self.nodes
        let index = Self.index(nodes)
        return List(selection: $selection) {
            ForEach(nodes) { node in
                TestTreeRow(node: node, session: session, expanded: $expanded, forceExpanded: !search.isEmpty)
            }
            .listRowSeparator(.hidden)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 26)
        .contextMenu(forSelectionType: String.self) { ids in
            let selected = ids.compactMap { index[$0] }
            if let node = selected.first {
                menu(for: node, selected: selected)
            }
        } primaryAction: { ids in
            if let id = ids.first, let node = index[id] { open(node) }
        }
        .onAppear {
            guard !didSetInitialExpansion else { return }
            didSetInitialExpansion = true
            // Suites and folders open, files closed.
            expanded = Set(Self.flatten(nodes).filter { $0.kind == .suite || $0.kind == .directory }.map(\.id))
        }
        .padding(.vertical, DeckMetrics.spacingXS)
        .clipShape(RoundedRectangle(cornerRadius: DeckStyle.cardCornerRadius, style: .continuous))
        .deckCard()
        .overlay(alignment: .bottom) {
            if !catalog.unreadableFiles.isEmpty {
                NoticeBanner(tone: .warning, message: "Could not read \(catalog.unreadableFiles.count) file(s): \(catalog.unreadableFiles.prefix(3).joined(separator: ", "))")
                    .padding()
            }
        }
    }

    @ViewBuilder
    private func menu(for node: TestTreeNode, selected: [TestTreeNode]) -> some View {
        Button(selected.count > 1 ? "Run \(selected.count) Items" : "Run") {
            start(TestTreeNode.runScope(for: selected.isEmpty ? [node] : selected))
        }
        .disabled(session.defaultProfile == nil)
        Button("Save as Run Configuration…") {
            let scope = TestTreeNode.runScope(for: selected.isEmpty ? [node] : selected)
            newConfiguration = RunConfiguration(projectId: session.projectID, name: scope.title, steps: [.init(scope: scope)])
        }
        Divider()
        if node.file != nil {
            Button("Open in \(ExternalApps.preferredEditor?.name ?? "Editor")") { open(node) }
            Button("Show in Finder") {
                if let file = node.file { ExternalApps.revealInFinder(project.url.appendingPathComponent(file)) }
            }
            Divider()
        }
        Button("Copy Name") { copy(node.name) }
        if let test = node.test {
            Button("Copy Test ID") { copy(test.id) }
        }
        if let file = node.file {
            Button("Copy Path") { copy(file + (node.kind == .test ? ":\(node.line ?? 1)" : "")) }
        }
    }

    private func open(_ node: TestTreeNode) {
        guard let file = node.file else {
            if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
            return
        }
        Task {
            do { try await ExternalApps.openFile(project.url.appendingPathComponent(file), line: node.line) }
            catch { appState.show(.error, "Could not open \(file): \(error.localizedDescription)") }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var allContainerIDs: Set<String> {
        Set(Self.flatten(nodes).filter { $0.children != nil }.map(\.id))
    }

    private static func flatten(_ nodes: [TestTreeNode]) -> [TestTreeNode] {
        nodes.flatMap { [$0] + flatten($0.children ?? []) }
    }

    private static func index(_ nodes: [TestTreeNode]) -> [String: TestTreeNode] {
        Dictionary(flatten(nodes).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

// MARK: - Run bar

/// Run controls and the state of the current / last run: progress while running, a clear
/// verdict with counts when it ends.
private struct RunBar: View {
    let session: ProjectSession
    let selectionCount: Int
    @Binding var collectCoverage: Bool
    let onRun: () -> Void
    let onRunConfiguration: (RunConfiguration) -> Void
    let onSaveSelection: () -> Void
    let onRunFailed: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingS) {
                Button(action: onRun) {
                    Label(selectionCount == 0 ? "Run All" : "Run Selection", systemImage: "play.fill")
                        .frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(session.catalog?.runner == nil || session.defaultProfile == nil)
                .help(session.defaultProfile.map { "Run with \($0.name) (⌘R)" } ?? "Create an execution profile first")

                Menu {
                    if session.configurations.isEmpty {
                        Text("No saved configurations")
                    }
                    ForEach(session.configurations) { c in
                        Button {
                            onRunConfiguration(c)
                        } label: {
                            Text(c.name)
                            Text(c.summary)
                        }
                    }
                    Divider()
                    Button(selectionCount == 0 ? "Save All Tests as Configuration…" : "Save Selection as Configuration…", action: onSaveSelection)
                } label: {
                    Label("Configurations", systemImage: "list.bullet.rectangle")
                }
                .fixedSize()
                .disabled(session.catalog?.runner == nil || session.defaultProfile == nil)
                .help("Run a saved configuration")

                Button(action: onRunFailed) {
                    Label("Run Failed", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.deckOutline(accent: .orange))
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(session.failedTests.isEmpty || session.defaultProfile == nil || session.isRunning)
                .help("Run again only the tests that failed (⇧⌘R)")

                Button(action: onStop) {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.deckOutline(accent: .red))
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!session.isRunning)
                .help("Stop the run and every process it started (⌘.)")

                Toggle(isOn: $collectCoverage) {
                    Label("Coverage", systemImage: "chart.bar.doc.horizontal")
                }
                .toggleStyle(.button)
                .help("Collect code coverage in the next runs (needs PCOV or Xdebug); results in the Coverage page")

                Toggle(isOn: Binding(get: { session.isWatching }, set: { session.setWatching($0) })) {
                    Label(session.isWatching ? "Watching" : "Watch", systemImage: session.isWatching ? "eye.fill" : "eye")
                }
                .toggleStyle(.button)
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(session.catalog?.runner == nil || session.defaultProfile == nil)
                .help("Watch Mode: run the related tests again every time you save a file (⌥⌘L)")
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
        if let run = session.currentRun {
            if run.isActive {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text(run.status == .running ? "Running \(run.title)" : run.status.title)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text("\(run.reportedCount) / \(run.expectedCount)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(min(run.reportedCount, max(run.expectedCount, 1))), total: Double(max(run.expectedCount, 1)))
                        .progressViewStyle(.linear)
                        .tint(run.results.failures.isEmpty ? Color.green : Color.red)
                        .frame(maxWidth: 360)
                }
                counts(run)
            } else {
                verdict(run)
                counts(run)
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.title).font(.callout).lineLimit(1)
                    Text("\(run.profileName)\(durationText(run)) · \(run.finishedAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text("No run yet").font(.body.weight(.semibold))
                Text(session.defaultProfile.map { "Tests run with \($0.name)" } ?? "Create an execution profile in Environments")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func verdict(_ run: TestRunState) -> some View {
        let (text, color, symbol): (String, Color, String) = switch run.status {
        case .passed: ("Passed", .green, "checkmark.circle.fill")
        case .failed: ("Failed", .red, "xmark.circle.fill")
        case .cancelled: ("Stopped", .gray, "stop.circle.fill")
        case .timedOut: ("Timed out", .orange, "clock.badge.exclamationmark")
        default: (run.status.title, .orange, "exclamationmark.triangle.fill")
        }
        return Label(text, systemImage: symbol)
            .font(.title3.weight(.bold))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func counts(_ run: TestRunState) -> some View {
        let r = run.results
        let failed = r.count(.failed) + r.count(.error)
        let skipped = r.count(.skipped) + r.count(.incomplete)
        HStack(spacing: 6) {
            CountPill(r.count(.passed), "passed", systemImage: "checkmark", color: .green)
            if failed > 0 { CountPill(failed, "failed", systemImage: "xmark", color: .red) }
            if r.count(.risky) > 0 { CountPill(r.count(.risky), "risky", systemImage: "exclamationmark.triangle", color: .orange) }
            if skipped > 0 { CountPill(skipped, "skipped or incomplete", systemImage: "forward", color: .gray) }
        }
    }

    private func durationText(_ run: TestRunState) -> String {
        guard let d = run.duration else { return "" }
        let seconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        return String(format: " · %.1fs", seconds)
    }
}

// MARK: - Tree rows

/// One node and, when expanded, its children (recursive through AnyView).
private struct TestTreeRow: View {
    let node: TestTreeNode
    let session: ProjectSession
    @Binding var expanded: Set<String>
    let forceExpanded: Bool

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(children) { child in
                    AnyView(TestTreeRow(node: child, session: session, expanded: $expanded, forceExpanded: forceExpanded))
                }
                .listRowSeparator(.hidden)
            } label: {
                TestNodeLabel(node: node, status: session.status(of: node), outcomes: [])
            }
            .tag(node.id)
        } else {
            TestNodeLabel(node: node, status: session.status(of: node),
                          outcomes: node.test.flatMap { session.board.outcomes[$0.id] } ?? [])
                .tag(node.id)
        }
    }

    private var isExpanded: Binding<Bool> {
        Binding {
            forceExpanded || expanded.contains(node.id)
        } set: { open in
            if open { expanded.insert(node.id) } else { expanded.remove(node.id) }
        }
    }
}

private struct TestNodeLabel: View {
    let node: TestTreeNode
    let status: TestStatus
    /// Latest results of a test (one per data set).
    let outcomes: [TestOutcome]

    private var runStatus: RunStatus { RunStatus(rawValue: status.rawValue) ?? .notRun }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(node.name)
                        .fontWeight(node.kind == .suite ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let test = node.test { badges(test) }
                }
                if let message = failureLine {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: DeckMetrics.spacingS)
            if let duration {
                Text(duration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if node.kind == .test, let line = node.line {
                Text(":\(line)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            } else if node.children != nil {
                Text("\(node.testCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.secondary.opacity(0.12), in: Capsule())
            }
        }
        .padding(.vertical, 1)
        .help(node.test?.id ?? node.file ?? node.name)
    }

    /// First line of the failure message, under a failed test.
    private var failureLine: String? {
        guard status.isFailure || status == .risky else { return nil }
        let failure = outcomes.first { $0.status.isFailure || $0.status == .risky }
        return failure?.message?.split(separator: "\n").first.map(String.init)
    }

    private var duration: String? {
        let ms = outcomes.compactMap(\.durationMs).reduce(0, +)
        guard !outcomes.isEmpty, ms > 0 else { return nil }
        return ms >= 1000 ? String(format: "%.2fs", ms / 1000) : String(format: "%.0f ms", ms)
    }

    @ViewBuilder
    private var icon: some View {
        if node.kind == .test || status != .notRun {
            // Tests always show their status; containers once something has run.
            RunStatusIcon(runStatus, size: node.kind == .test ? 13 : 14)
        } else {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
                .accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch node.kind {
        case .suite: "square.stack.3d.up"
        case .directory: "folder"
        case .file: "doc.text"
        case .testClass: "c.square"
        case .describe: "text.bubble"
        case .test: "circle"
        }
    }

    private var color: Color {
        switch node.kind {
        case .suite: DeckStyle.accent
        case .testClass: .purple
        case .describe: .teal
        default: .secondary
        }
    }

    @ViewBuilder
    private func badges(_ test: DiscoveredTest) -> some View {
        if test.hasDataset {
            Image(systemName: "tablecells")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Runs once per data set")
        }
        if test.isTodo {
            Tag(text: "todo", color: .blue)
        } else if test.isSkippedInSource {
            Tag(text: "skip", color: .gray)
        }
        ForEach(test.groups, id: \.self) { Tag(text: $0, color: .secondary) }
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.13), in: Capsule())
    }
}
