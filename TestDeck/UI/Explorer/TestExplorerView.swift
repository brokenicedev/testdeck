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
    /// Tag shown in the tree (nil: every test).
    @State private var tagFilter: Int64?
    /// Nodes that get a new tag (New Tag… in the context menu).
    @State private var newTagTargets: [String]?
    @State private var newTagName = ""
    @State private var showTagManager = false
    @State private var statusFilter: StatusFilter = .all
    @AppStorage("explorerSort") private var sort: TestTreeSort = .source
    @State private var expanded: Set<String> = []
    @State private var didSetInitialExpansion = false
    @State private var selection: Set<String> = []
    @AppStorage("explorerInspectorVisible") private var showInspector = true
    @State private var newConfiguration: RunConfiguration?
    @AppStorage("explorerCollectCoverage") private var collectCoverage = false
    @State private var pendingE2E: E2EPendingRun?

    enum StatusFilter: String, CaseIterable {
        case all, failed, passed, skipped, notRun

        var label: String {
            switch self {
            case .all: tr("All")
            case .failed: tr("Failed")
            case .passed: tr("Passed")
            case .skipped: tr("Skipped / incomplete")
            case .notRun: tr("Not run")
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
            RunBar(session: session, selectionCount: selection.count,
                   filteredCount: isFiltered ? nodes.reduce(0) { $0 + $1.testCount } : nil,
                   collectCoverage: $collectCoverage,
                   onRun: { runSelection() },
                   onRunPHP: { start(.all) },
                   onRunE2E: { startE2E(specs: nil) },
                   onRunJS: { startJS(files: nil) },
                   onRunPlaywright: { startPlaywright(files: nil) },
                   onOpenPlaywrightUI: {
                       Task {
                           do { try await session.openPlaywrightUI() } catch { appState.show(.error, error.localizedDescription) }
                       }
                   },
                   onRunEverything: { runEverything() },
                   onRunConfiguration: { c in
                       Task {
                           do { try await session.run(configuration: c) }
                           catch { appState.show(.error, error.localizedDescription) }
                       }
                   },
                   onSaveSelection: { saveSelectionAsConfiguration() },
                   onRunFailed: { runFailed() },
                   onStop: { Task { await session.stop(); await session.stopCypress(); await session.stopJSUnit(); await session.stopPlaywright() } })
            if let cypress = session.cypress {
                E2EStrip(session: session, catalog: cypress)
            }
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
            inspector
                .inspectorColumnWidth(min: 300, ideal: 380, max: 640)
        }
        .sheet(item: $pendingE2E) { pending in
            E2EDatabaseConfirmation(pending: pending, onCancel: { pendingE2E = nil }) {
                pendingE2E = nil
                startE2E(specs: pending.specs, only: pending.only, confirmed: true)
            }
        }
        .sheet(item: $newConfiguration) { c in
            ConfigurationEditorSheet(configuration: c, session: session)
        }
        .sheet(isPresented: $showTagManager) {
            TagManagerSheet(session: session, tree: unfilteredNodes)
        }
        .alert(tr("New Tag"), isPresented: Binding(get: { newTagTargets != nil }, set: { if !$0 { newTagTargets = nil } })) {
            TextField(tr("Name, e.g. estimate"), text: $newTagName)
            Button(tr("Create")) { createTag() }
            Button(tr("Cancel"), role: .cancel) { newTagTargets = nil }
        } message: {
            Text(tr("A tag groups PHP, JavaScript and E2E tests. On a folder or a file it also covers the tests added later."))
        }
        .onChange(of: session.tags) { _, tags in
            if let id = tagFilter, !tags.contains(where: { $0.id == id }) { tagFilter = nil }
        }
    }

    /// A filter hides some tests: the green button runs only what is shown.
    private var isFiltered: Bool {
        !search.isEmpty || !suiteFilter.isEmpty || !groupFilter.isEmpty || statusFilter != .all || activeTag != nil
    }

    // MARK: Tags

    /// The tag picked in the filter, with its members.
    private var activeTag: TaggedNodes? {
        tagFilter.flatMap { id in session.tags.first { $0.id == id } }
    }

    /// The whole tree, without filters: what a tag runs.
    private var unfilteredNodes: [TestTreeNode] {
        guard let catalog = session.catalog else { return [] }
        return buildNodes(catalog: catalog, suite: "", include: { _ in true })
    }

    private func createTag() {
        guard let targets = newTagTargets else { return }
        newTagTargets = nil
        do {
            try session.createTag(named: newTagName, on: targets)
        } catch {
            appState.show(.error, error.localizedDescription)
        }
    }

    @ViewBuilder
    private func tagMenu(_ targets: [TestTreeNode]) -> some View {
        let ids = targets.map(\.id)
        Menu(tr("Tags")) {
            ForEach(session.tags) { tagged in
                let on = ids.allSatisfy(tagged.nodeIds.contains)
                Button {
                    do { try session.setTag(tagged.tag, !on, on: ids) } catch { appState.show(.error, error.localizedDescription) }
                } label: {
                    if on { Label(tagged.tag.name, systemImage: "checkmark") } else { Text(tagged.tag.name) }
                }
            }
            if !session.tags.isEmpty { Divider() }
            Button(tr("New Tag…")) {
                newTagName = ""
                newTagTargets = ids
            }
            if !session.tags.isEmpty {
                Button(tr("Manage Tags…")) { showTagManager = true }
            }
        }
    }

    @ViewBuilder
    private var inspector: some View {
        if let node = selectedNode, node.isPlaywright {
            if let test = node.test, let outcome = session.playwrightResults[test.id] {
                E2EInspector(outcome: outcome, root: session.root, onOpen: { file, line in open(file: file, line: line) },
                             onOpenTrace: { trace in
                                 Task {
                                     do { try await session.openPlaywrightTrace(trace) } catch { appState.show(.error, error.localizedDescription) }
                                 }
                             })
                    .padding(DeckMetrics.spacingM)
            } else {
                E2ENodeInspector(node: node, session: session) { run(nodes: [node]) }
            }
        } else if let node = selectedNode, node.isJSUnit {
            if let test = node.test, let outcome = session.jsUnitResults[test.id] {
                E2EInspector(outcome: outcome, root: session.root) { file, line in open(file: file, line: line) }
                    .padding(DeckMetrics.spacingM)
            } else {
                E2ENodeInspector(node: node, session: session) { run(nodes: [node]) }
            }
        } else if let node = selectedNode, node.isE2E {
            if let test = node.test, let outcome = session.cypressResults[test.id] {
                E2EInspector(outcome: outcome, root: session.root) { file, line in open(file: file, line: line) }
                    .padding(DeckMetrics.spacingM)
            } else {
                E2ENodeInspector(node: node, session: session) { run(nodes: [node]) }
            }
        } else {
            TestInspectorView(project: project, session: session, node: selectedNode,
                              onSelect: { id in selection = [id]; revealParents(of: id) },
                              onRun: { start($0) })
        }
    }

    // MARK: Running

    /// Run All / Run Selection: PHP nodes with PHPUnit / Pest, Vitest / Jest and Cypress nodes
    /// with their runner (all in the project's queue, one after the other).
    private func runSelection() {
        let shown = nodes
        let index = Self.index(shown)
        let selected = selection.compactMap { index[$0] }
        if isFiltered {
            // What is on screen: the filtered tree, or the selection inside it.
            let full = TestTagging.counts(unfilteredNodes)
            let targets = TestTagging.runnable(selected.isEmpty ? shown : selected, fullCounts: full)
            if !targets.isEmpty { run(nodes: targets) }
            return
        }
        if selected.isEmpty {
            if session.catalog?.runner != nil { start(.all) }
            else if session.jsUnit != nil { startJS(files: nil) }
            else if session.cypress != nil { startE2E(specs: nil) }
            else if session.playwright != nil { startPlaywright(files: nil) }
        } else {
            run(nodes: selected)
        }
    }

    private func run(nodes selected: [TestTreeNode]) {
        let php = selected.filter(\.isPHP)
        let e2e = selected.filter(\.isE2E)
        let js = selected.filter(\.isJSUnit)
        let pw = selected.filter(\.isPlaywright)
        if !php.isEmpty { start(TestTreeNode.runScope(for: php)) }
        if !js.isEmpty {
            startJS(files: js.contains { $0.kind == .suite } ? nil : Array(Set(js.flatMap(\.tests).map(\.file))).sorted())
        }
        if !e2e.isEmpty {
            if e2e.contains(where: { $0.kind == .suite }) {
                startE2E(specs: nil)
            } else {
                let tests = Array(Set(e2e.flatMap(\.tests)))
                startE2E(specs: Array(Set(tests.map(\.file))).sorted(),
                         only: CypressOnly.selection(tests, in: nodes.flatMap(\.tests)))
            }
        }
        if !pw.isEmpty {
            if pw.contains(where: { $0.kind == .suite }) {
                startPlaywright(files: nil)
            } else {
                let tests = Array(Set(pw.flatMap(\.tests)))
                startPlaywright(files: Array(Set(tests.map(\.file))).sorted(),
                                only: CypressOnly.selection(tests, in: nodes.flatMap(\.tests)))
            }
        }
    }

    private func runFailed() {
        if !session.failedTests.isEmpty { start(.tests(session.failedTests)) }
        let files = session.failedJSUnitFiles
        if !files.isEmpty { startJS(files: files) }
        let specs = session.failedCypressSpecs
        if !specs.isEmpty { startE2E(specs: specs) }
        let pwFiles = session.failedPlaywrightFiles
        if !pwFiles.isEmpty { startPlaywright(files: pwFiles) }
    }

    /// PHP, then the JavaScript unit tests, then the E2E specs.
    private func runEverything() {
        if session.catalog?.runner != nil, session.defaultProfile != nil { start(.all) }
        if session.jsUnit != nil, session.hasJSUnitBinary { startJS(files: nil) }
        if session.cypress != nil, session.hasCypressBinary { startE2E(specs: nil) }
        if session.playwright != nil, session.hasPlaywrightBinary { startPlaywright(files: nil) }
    }

    private func startPlaywright(files: [String]?, only: [DiscoveredTest]? = nil) {
        let title = only.map(Self.testsTitle)
            ?? files.map { $0.count == 1 ? ($0[0] as NSString).lastPathComponent : "\($0.count) Playwright files" } ?? tr("All Playwright tests")
        Task {
            do { try await session.runPlaywright(files: files, title: title, only: only) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func startJS(files: [String]?) {
        let name = session.jsUnit?.framework.displayName ?? "JS"
        let title = files.map { $0.count == 1 ? ($0[0] as NSString).lastPathComponent : "\($0.count) \(name) files" } ?? tr("All {1} tests", "\(name)")
        Task {
            do { try await session.runJSUnit(files: files, title: title, coverage: collectCoverage) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    /// Cypress run, after the database confirmation when the specs could hit the dev database.
    /// "checkout › pays with card", or "3 tests".
    private static func testsTitle(_ tests: [DiscoveredTest]) -> String {
        guard tests.count == 1, let t = tests.first else { return tr("{1} tests", "\(tests.count)") }
        return (t.describePath + [t.name]).joined(separator: " › ")
    }

    private func startE2E(specs: [String]?, only: [DiscoveredTest]? = nil, confirmed: Bool = false) {
        let title = only.map(Self.testsTitle)
            ?? specs.map { $0.count == 1 ? ($0[0] as NSString).lastPathComponent : "\($0.count) E2E specs" } ?? tr("All E2E specs")
        if !confirmed, let risk = session.cypressRunRisk(specs) {
            pendingE2E = E2EPendingRun(specs: specs, only: only, title: title, risk: risk, resetting: session.resettingSpecs(specs))
            return
        }
        Task {
            do { try await session.runCypress(specs: specs, title: title, only: only) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func start(_ scope: RunScope, confirmed: Bool = false) {
        Task {
            do { try await session.run(scope, coverage: collectCoverage, confirmed: confirmed) }
            catch { appState.show(.error, error.localizedDescription) }
        }
    }

    private func saveSelectionAsConfiguration() {
        let scope = selectedScope
        newConfiguration = RunConfiguration(projectId: session.projectID, name: scope == .all ? tr("All tests") : scope.title,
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
            FilterField(tr("Search tests"), text: $search, maxWidth: 300)
            if let catalog = session.catalog, catalog.suites.count + extraSuites.count > 1 {
                FilterMenu(tr("Suite"), systemImage: "square.stack.3d.up", selection: $suiteFilter,
                           options: [("", tr("All suites"))] + catalog.suites.map { ($0.name, $0.name) } + extraSuites.map { ($0, $0) },
                           defaultValue: "")
            }
            if let groups = session.catalog?.allGroups, !groups.isEmpty {
                FilterMenu(tr("Group"), systemImage: "square.grid.2x2", selection: $groupFilter,
                           options: [("", tr("All groups"))] + groups.map { ($0, $0) }, defaultValue: "")
            }
            if !session.tags.isEmpty {
                FilterMenu(tr("Tag"), systemImage: "tag", selection: $tagFilter,
                           options: [(nil, tr("All tags"))] + session.tags.map { (Optional($0.id), $0.tag.name) }, defaultValue: nil)
            }
            if !session.board.isEmpty || !session.cypressResults.isEmpty || !session.jsUnitResults.isEmpty || !session.playwrightResults.isEmpty {
                FilterMenu(tr("Status"), systemImage: "line.3.horizontal.decrease.circle", selection: $statusFilter,
                           options: StatusFilter.allCases.map { ($0, $0.label) }, defaultValue: .all)
            }
            FilterMenu(tr("Sort"), systemImage: "arrow.up.arrow.down", selection: $sort,
                       options: [(.source, tr("Source order")), (.name, tr("Name"))], defaultValue: .source)
            Spacer(minLength: DeckMetrics.spacingM)
            if let catalog = session.catalog, catalog.testCount + otherTestCount > 0 {
                Text(summary(catalog))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button { expanded = allContainerIDs } label: { Image(systemName: "rectangle.expand.vertical") }
                    .buttonStyle(.deckIcon())
                    .help(tr("Expand all"))
                Button { expanded = [] } label: { Image(systemName: "rectangle.compress.vertical") }
                    .buttonStyle(.deckIcon())
                    .help(tr("Collapse all"))
            }
            Button { showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(.deckIcon(accent: showInspector ? DeckStyle.accent : .secondary))
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showInspector ? tr("Hide details (⌥⌘I)") : tr("Show details (⌥⌘I)"))
        }
    }

    private static let e2eSuiteName = "E2E · Cypress"
    private static let playwrightSuiteName = "E2E · Playwright"

    /// JavaScript, Cypress and Playwright tests.
    private var otherTestCount: Int {
        (session.cypress?.testCount ?? 0) + (session.jsUnit?.testCount ?? 0) + (session.playwright?.testCount ?? 0)
    }

    private var jsSuiteName: String? { session.jsUnit.map { tr("JS · {1}", "\($0.framework.displayName)") } }

    /// The JavaScript suites shown after the PHP ones.
    private var extraSuites: [String] {
        [jsSuiteName, session.cypress == nil ? nil : Self.e2eSuiteName, session.playwright == nil ? nil : Self.playwrightSuiteName]
            .compactMap { $0 }
    }

    private func summary(_ catalog: TestCatalog) -> String {
        let shown = nodes.reduce(0) { $0 + $1.testCount }
        let cypress = session.cypress?.testCount ?? 0
        let pw = session.playwright?.testCount ?? 0
        let e2e = cypress + pw
        let js = session.jsUnit?.testCount ?? 0
        let total = catalog.testCount + e2e + js
        let runners = [catalog.runner.map { $0 == .pest ? "Pest" : "PHPUnit" }, js > 0 ? session.jsUnit?.framework.displayName : nil,
                       cypress > 0 ? "Cypress" : nil, pw > 0 ? "Playwright" : nil].compactMap { $0 }
            .joined(separator: " + ")
        if shown == total {
            if e2e + js == 0 { return tr("{1} tests · {2} files · {3}", "\(catalog.testCount)", "\(catalog.fileCount)", "\(runners)") }
            let parts = [catalog.testCount > 0 ? tr("{1} PHP", "\(catalog.testCount)") : nil, js > 0 ? tr("{1} JS", "\(js)") : nil, e2e > 0 ? tr("{1} E2E", "\(e2e)") : nil]
            return parts.compactMap { $0 }.joined(separator: " + ") + tr(" tests · {1}", "\(runners)")
        }
        return tr("{1} of {2} tests · {3}", "\(shown)", "\(total)", "\(runners)")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let catalog = session.catalog {
            if catalog.runner == nil, session.cypress == nil, session.jsUnit == nil, session.playwright == nil {
                emptyCard {
                    ContentUnavailableView {
                        Label(tr("No PHP test framework"), systemImage: "testtube.2")
                    } description: {
                        Text(tr("Install PHPUnit or Pest: the wizard shows the commands before running them."))
                    } actions: {
                        Button {
                            onOpenWizard()
                        } label: {
                            Label(tr("Set Up Testing…"), systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if catalog.testCount == 0, otherTestCount == 0 {
                emptyCard {
                    ContentUnavailableView {
                        Label(tr("No tests found"), systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text(tr("No test files in {1}. Files must end with the suite's suffix (Test.php by default).", "\(catalog.suites.flatMap(\.roots).joined(separator: ", "))"))
                    }
                }
            } else if nodes.isEmpty {
                emptyCard { ContentUnavailableView.search(text: search) }
            } else {
                tree(catalog)
            }
        } else {
            emptyCard { ProgressView(tr("Discovering tests…")) }
        }
    }

    private func emptyCard(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .deckCard()
    }

    private var nodes: [TestTreeNode] {
        guard let catalog = session.catalog else { return [] }
        let include: (DiscoveredTest) -> Bool = { test in
            statusFilter.matches(session.status(of: test))
                && (groupFilter.isEmpty || test.groups.contains(groupFilter))
                && (search.isEmpty || test.name.matchesFilter(search) || test.file.matchesFilter(search)
                    || (test.className?.matchesFilter(search) ?? false)
                    || test.describePath.contains { $0.matchesFilter(search) })
        }
        let nodes = buildNodes(catalog: catalog, suite: suiteFilter, include: include)
        return activeTag.map { TestTagging.filter(nodes, members: $0.nodeIds) } ?? nodes
    }

    private func buildNodes(catalog: TestCatalog, suite suiteFilter: String, include: @escaping (DiscoveredTest) -> Bool) -> [TestTreeNode] {
        let filteredCatalog = suiteFilter.isEmpty ? catalog
            : TestCatalog(runner: catalog.runner, suites: catalog.suites.filter { $0.name == suiteFilter }, unreadableFiles: [])
        let phpSuiteShown = suiteFilter.isEmpty || !extraSuites.contains(suiteFilter)
        var nodes = phpSuiteShown ? TestTreeBuilder.build(filteredCatalog, sort: sort, include: include) : []
        // JavaScript unit tests: one more suite.
        if let jsUnit = session.jsUnit, suiteFilter.isEmpty || suiteFilter == jsSuiteName,
           let js = TestTreeBuilder.buildJSUnit(jsUnit, sort: sort, include: include) {
            nodes.append(js)
        }
        if let playwright = session.playwright, suiteFilter.isEmpty || suiteFilter == Self.playwrightSuiteName,
           let pw = TestTreeBuilder.buildPlaywright(playwright, sort: sort, include: include) {
            nodes.append(pw)
        }
        // Browser tests: one more suite, shown with every suite or when picked in the filter.
        if let cypress = session.cypress, suiteFilter.isEmpty || suiteFilter == Self.e2eSuiteName,
           let e2e = TestTreeBuilder.buildCypress(cypress, sort: sort, include: include) {
            nodes.append(e2e)
        }
        return nodes
    }

    /// The rows on screen: every node whose ancestors are all expanded, with its depth.
    static func visibleRows(_ nodes: [TestTreeNode], expanded: Set<String>, all: Bool,
                            depth: Int = 0) -> [(node: TestTreeNode, depth: Int)] {
        nodes.flatMap { node -> [(node: TestTreeNode, depth: Int)] in
            var rows = [(node: node, depth: depth)]
            if let children = node.children, all || expanded.contains(node.id) {
                rows += visibleRows(children, expanded: expanded, all: all, depth: depth + 1)
            }
            return rows
        }
    }

    /// ← / → close or open the selected folders, files and classes, like a disclosure triangle.
    private func setExpanded(_ open: Bool) -> KeyPress.Result {
        let index = Self.index(nodes)
        let containers = selection.filter { index[$0]?.children != nil }
        guard !containers.isEmpty else { return .ignored }
        if open { expanded.formUnion(containers) } else { expanded.subtract(containers) }
        return .handled
    }

    private func tree(_ catalog: TestCatalog) -> some View {
        let nodes = self.nodes
        let index = Self.index(nodes)
        // A flat list of the visible rows: nested DisclosureGroups in a List sometimes draw
        // rows on top of each other on macOS when branches open or statuses change.
        let rows = Self.visibleRows(nodes, expanded: expanded, all: !search.isEmpty)
        return List(selection: $selection) {
            ForEach(rows, id: \.node.id) { row in
                TestTreeRow(node: row.node, depth: row.depth, session: session, expanded: $expanded,
                            forceExpanded: !search.isEmpty)
                    .tag(row.node.id)
            }
            .listRowSeparator(.hidden)
        }
        .onKeyPress(.rightArrow) { setExpanded(true) }
        .onKeyPress(.leftArrow) { setExpanded(false) }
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
        let targets = selected.isEmpty ? [node] : selected
        Button(selected.count > 1 ? tr("Run {1} Items", "\(selected.count)")
               : node.isE2E && node.kind != .file && node.kind != .suite ? tr("Run Spec with Cypress")
               : node.isJSUnit && node.kind != .file && node.kind != .suite ? tr("Run File with {1}", "\(session.jsUnit?.framework.displayName ?? "Node")")
               : node.isPlaywright && node.kind != .file && node.kind != .suite ? tr("Run File with Playwright")
               : tr("Run")) {
            run(nodes: targets)
        }
        .disabled((targets.contains(where: \.isPHP) && session.defaultProfile == nil)
                  || (targets.contains(where: \.isE2E) && !session.hasCypressBinary)
                  || (targets.contains(where: \.isJSUnit) && !session.hasJSUnitBinary)
                  || (targets.contains(where: \.isPlaywright) && !session.hasPlaywrightBinary))
        if targets.allSatisfy(\.isPHP) {
            Button(tr("Save as Run Configuration…")) {
                let scope = TestTreeNode.runScope(for: targets)
                newConfiguration = RunConfiguration(projectId: session.projectID, name: scope.title, steps: [.init(scope: scope)])
            }
        }
        tagMenu(targets)
        Divider()
        if node.file != nil {
            Button(tr("Open in {1}", "\(ExternalApps.preferredEditor?.name ?? tr("Editor"))")) { open(node) }
            Button(tr("Show in Finder")) {
                if let file = node.file { ExternalApps.revealInFinder(project.url.appendingPathComponent(file)) }
            }
            Divider()
        }
        Button(tr("Copy Name")) { copy(node.name) }
        if let test = node.test {
            Button(tr("Copy Test ID")) { copy(test.id) }
        }
        if let file = node.file {
            Button(tr("Copy Path")) { copy(file + (node.kind == .test ? ":\(node.line ?? 1)" : "")) }
        }
    }

    private func open(file: String, line: Int?) {
        Task {
            do { try await ExternalApps.openFile(project.url.appendingPathComponent(file), line: line) }
            catch { appState.show(.error, tr("Could not open {1}: {2}", "\(file)", "\(error.localizedDescription)")) }
        }
    }

    private func open(_ node: TestTreeNode) {
        guard let file = node.file else {
            if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
            return
        }
        Task {
            do { try await ExternalApps.openFile(project.url.appendingPathComponent(file), line: node.line) }
            catch { appState.show(.error, tr("Could not open {1}: {2}", "\(file)", "\(error.localizedDescription)")) }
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
    /// Tests shown by the filters (nil: no filter).
    let filteredCount: Int?
    @Binding var collectCoverage: Bool
    let onRun: () -> Void
    let onRunPHP: () -> Void
    let onRunE2E: () -> Void
    let onRunJS: () -> Void
    let onRunPlaywright: () -> Void
    let onOpenPlaywrightUI: () -> Void
    let onRunEverything: () -> Void
    let onRunConfiguration: (RunConfiguration) -> Void
    let onSaveSelection: () -> Void
    let onRunFailed: () -> Void
    let onStop: () -> Void

    private var runTitle: String {
        if selectionCount == 0, let filteredCount { return tr("Run Filtered ({1})", "\(filteredCount)") }
        return switch selectionCount {
        case 0: tr("Run All")
        case 1: tr("Run Selection")
        default: tr("Run Selection ({1})", "\(selectionCount)")
        }
    }

    var body: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingS) {
                Button(action: onRun) {
                    Label(runTitle, systemImage: "play.fill")
                        .frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .keyboardShortcut("r", modifiers: .command)
                .disabled((!canRunPHP && !canRunE2E && !canRunJS && !canRunPW) || filteredCount == 0)
                .help(runHelp)

                if session.cypress != nil || session.jsUnit != nil || session.playwright != nil {
                    Menu {
                        Button(tr("Run PHP Tests"), action: onRunPHP).disabled(!canRunPHP)
                        if let js = session.jsUnit {
                            Button(tr("Run All JS Tests ({1})", "\(js.framework.displayName)"), action: onRunJS).disabled(!canRunJS)
                        }
                        if session.cypress != nil {
                            Button(tr("Run All E2E Specs (Cypress)"), action: onRunE2E).disabled(!canRunE2E)
                        }
                        if session.playwright != nil {
                            Button(tr("Run All Playwright Tests"), action: onRunPlaywright).disabled(!canRunPW)
                        }
                        Divider()
                        Button(everythingTitle, action: onRunEverything).disabled([canRunPHP, canRunJS, canRunE2E, canRunPW].filter { $0 }.count < 2)
                        if session.playwright != nil {
                            Divider()
                            Button(tr("Open Playwright UI Mode"), action: onOpenPlaywrightUI).disabled(!session.hasPlaywrightBinary)
                        }
                    } label: {
                        Label(tr("Runners"), systemImage: "square.stack.3d.down.right")
                    }
                    .fixedSize()
                    .help(tr("Run one runner's tests, or every runner one after the other"))
                }

                Menu {
                    if session.configurations.isEmpty {
                        Text(tr("No saved configurations"))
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
                    Button(selectionCount == 0 ? tr("Save All Tests as Configuration…") : tr("Save Selection as Configuration…"), action: onSaveSelection)
                } label: {
                    Label(tr("Configurations"), systemImage: "list.bullet.rectangle")
                }
                .fixedSize()
                .disabled(session.catalog?.runner == nil || session.defaultProfile == nil)
                .help(tr("Run a saved configuration"))

                Button(action: onRunFailed) {
                    Label(tr("Run Failed"), systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.deckOutline(accent: .orange))
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled((session.failedTests.isEmpty || session.defaultProfile == nil) && session.failedCypressSpecs.isEmpty
                          && session.failedJSUnitFiles.isEmpty && session.failedPlaywrightFiles.isEmpty
                          || session.isAnyRunActive)
                .help(tr("Run again only the tests that failed (⇧⌘R)"))

                Button(action: onStop) {
                    Label(tr("Stop"), systemImage: "stop.fill")
                }
                .buttonStyle(.deckOutline(accent: .red))
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!session.isAnyRunActive)
                .help(tr("Stop the run and every process it started (⌘.)"))

                // Coverage: PHP and Vitest / Jest (not Cypress). Watch Mode: PHP only.
                if session.catalog?.runner != nil || session.jsUnit != nil {
                    Toggle(isOn: $collectCoverage) {
                        Label(tr("Coverage"), systemImage: "chart.bar.doc.horizontal")
                    }
                    .toggleStyle(.button)
                    .help(coverageHelp)
                }
                if session.catalog?.runner != nil {

                    Toggle(isOn: Binding(get: { session.isWatching }, set: { session.setWatching($0) })) {
                        Label(session.isWatching ? tr("Watching") : tr("Watch"), systemImage: session.isWatching ? "eye.fill" : "eye")
                    }
                    .toggleStyle(.button)
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .disabled(session.defaultProfile == nil)
                    .help(tr("Watch Mode: run the related PHP tests again every time you save a file (⌥⌘L)"))
                }
            }
            .controlSize(.large)
            .layoutPriority(1)

            Divider().frame(height: 28)

            status
            Spacer(minLength: 0)
            if let source = lastRunReport {
                ExportMenu(formats: ReportFormat.allCases, iconOnly: true, source: source)
            }
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.vertical, DeckMetrics.spacingM)
        // No minimum width from the content: a fixed-size bar made the split view's minimum
        // width change while a run started (Run All → Run Selection, progress appearing) and
        // AppKit aborted inside the constraints pass. The status truncates before the buttons.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .deckCard()
    }

    /// Export of the run the bar shows, once it ended.
    private var lastRunReport: (() -> ReportSource?)? {
        let session = session
        if session.playwrightRunIsLatest, let run = session.playwrightRun {
            return run.isActive ? nil : { session.report(forE2ERun: run.id).map(ReportSource.init) }
        } else if session.jsUnitRunIsLatest, let run = session.jsUnitRun {
            return run.isActive ? nil : { session.report(forE2ERun: run.id).map(ReportSource.init) }
        } else if session.cypressRunIsLatest, let run = session.cypressRun {
            return run.isActive ? nil : { session.report(forE2ERun: run.id).map(ReportSource.init) }
        } else if let run = session.currentRun, !run.isActive {
            return {
                (try? session.historyStore?.run(id: run.id.uuidString)).flatMap { $0 }.map { ReportSource(session.report(for: $0)) }
            }
        }
        return nil
    }

    private var canRunPHP: Bool { session.catalog?.runner != nil && session.defaultProfile != nil }
    private var canRunE2E: Bool { session.cypress != nil && session.hasCypressBinary }
    private var canRunJS: Bool { session.jsUnit != nil && session.hasJSUnitBinary }
    /// Runners that need Node, not a PHP environment.
    private var nodeRunners: [String] {
        [session.jsUnit?.framework.displayName, session.cypress == nil ? nil : "Cypress", session.playwright == nil ? nil : "Playwright"]
            .compactMap { $0 }
    }

    private var canRunPW: Bool { session.playwright != nil && session.hasPlaywrightBinary }

    private var everythingTitle: String {
        let names = [canRunPHP ? "PHP" : nil, canRunJS ? "JS" : nil, canRunE2E ? "Cypress" : nil, canRunPW ? "Playwright" : nil].compactMap { $0 }
        return names.count < 2 ? tr("Run Everything") : tr("Run Everything: ") + names.joined(separator: tr(", then "))
    }

    private var coverageHelp: String {
        let php = session.catalog?.runner != nil ? tr("PHP runs (needs PCOV or Xdebug)") : nil
        let js = session.jsUnit.map { f -> String in
            f.framework == .vitest ? tr("Vitest runs (needs @vitest/coverage-v8 or -istanbul)") : tr("Jest runs")
        }
        return tr("Collect code coverage in the next ") + [php, js].compactMap { $0 }.joined(separator: tr(" and ")) + tr("; results in the Coverage page")
    }

    private var runHelp: String {
        if selectionCount == 0, filteredCount != nil { return tr("Run the tests shown by the filters: PHP, then JavaScript, then E2E (⌘R)") }
        if selectionCount > 0 { return tr("Run the selection: PHP tests with PHPUnit / Pest, E2E specs with Cypress (⌘R)") }
        if canRunPHP { return tr("Run the PHP tests with {1} (⌘R)", "\(session.defaultProfile?.name ?? "")") + (canRunE2E ? ". E2E specs from the E2E menu." : "") }
        if canRunJS { return tr("Run every {1} test (⌘R)", "\(session.jsUnit?.framework.displayName ?? "JS")") }
        if canRunE2E { return tr("Run every E2E spec with Cypress (⌘R)") }
        if canRunPW { return tr("Run every Playwright test (⌘R)") }
        return tr("Create an execution profile first")
    }

    @ViewBuilder
    private var status: some View {
        if session.playwrightRunIsLatest, let run = session.playwrightRun {
            PlaywrightRunStatus(run: run)
        } else if session.jsUnitRunIsLatest, let run = session.jsUnitRun {
            JSUnitRunStatus(run: run)
        } else if session.cypressRunIsLatest, let run = session.cypressRun {
            CypressRunStatus(session: session, run: run)
        } else if let run = session.currentRun {
            if run.isActive {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text(run.status == .running ? tr("Running {1}", "\(run.title)") : run.status.title)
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
                    Text("\(run.profileName)\(durationText(run)) · \(run.finishedAt.map { $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Localization.locale)) } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("No run yet")).font(.body.weight(.semibold))
                Text(session.catalog?.runner == nil && !nodeRunners.isEmpty
                     ? nodeRunners.joined(separator: tr(" and ")) + tr(" run on this Mac")
                     : session.defaultProfile.map { tr("Tests run with {1}", "\($0.name)") } ?? tr("Create an execution profile in Environments"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func verdict(_ run: TestRunState) -> some View {
        let (text, color, symbol): (String, Color, String) = switch run.status {
        case .passed: (tr("Passed"), .green, "checkmark.circle.fill")
        case .failed: (tr("Failed"), .red, "xmark.circle.fill")
        case .cancelled: (tr("Stopped"), .gray, "stop.circle.fill")
        case .timedOut: (tr("Timed out"), .orange, "clock.badge.exclamationmark")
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
            if skipped > 0 { CountPill(skipped, tr("skipped or incomplete"), systemImage: "forward", color: .gray) }
        }
    }

    private func durationText(_ run: TestRunState) -> String {
        guard let d = run.duration else { return "" }
        let seconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        return String(format: " · %.1fs", seconds)
    }
}

/// Run bar status of a Cypress run: spec progress, then the verdict.
private struct CypressRunStatus: View {
    let session: ProjectSession
    let run: CypressRunState

    var body: some View {
        let outcomes = run.reported.compactMap { session.cypressResults[$0] }
        let passed = outcomes.filter { $0.status == .passed }.count
        let failed = outcomes.filter { $0.status == .failed }.count
        let pending = outcomes.filter { $0.status == .pending }.count
        HStack(spacing: DeckMetrics.spacingL) {
            switch run.phase {
            case .queued, .running:
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text(run.progress.map { tr("E2E · {1}", "\($0.spec)") } ?? (run.phase == .queued ? tr("E2E · waiting for the run in progress") : tr("E2E · starting Cypress…")))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        if let p = run.progress {
                            Text(tr("spec {1} / {2}", "\(p.index)", "\(p.total)")).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: Double((run.progress?.index ?? 1) - 1), total: Double(max(run.progress?.total ?? 1, 1)))
                        .progressViewStyle(.linear)
                        .tint(failed == 0 ? Color.green : Color.red)
                        .frame(maxWidth: 260)
                }
            case .finished(let status):
                verdict(status)
            }
            HStack(spacing: 6) {
                CountPill(passed, "passed", systemImage: "checkmark", color: .green)
                if failed > 0 { CountPill(failed, "failed", systemImage: "xmark", color: .red) }
                if pending > 0 { CountPill(pending, "pending", systemImage: "forward", color: .gray) }
            }
            if case .finished = run.phase {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("E2E · {1}", "\(run.title)")).font(.callout).lineLimit(1)
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var caption: String {
        var parts = ["Cypress"]
        if let d = run.duration { parts.append(d.formatted(.units(allowed: [.minutes, .seconds], width: .narrow).locale(Localization.locale))) }
        if let detail = run.detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }

    private func verdict(_ status: E2ERun.Status) -> some View {
        let (text, color, symbol): (String, Color, String) = switch status {
        case .passed: (tr("Passed"), .green, "checkmark.circle.fill")
        case .failed: (tr("Failed"), .red, "xmark.circle.fill")
        case .cancelled: (tr("Stopped"), .gray, "stop.circle.fill")
        case .couldNotRun: (tr("Could not run"), .orange, "exclamationmark.triangle.fill")
        }
        return Label(text, systemImage: symbol)
            .font(.title3.weight(.bold))
            .foregroundStyle(color)
    }
}

/// Run bar status of a Vitest / Jest run: files done, then the verdict.
private struct JSUnitRunStatus: View {
    let run: JSUnitRunState

    var body: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            switch run.phase {
            case .queued, .running:
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text(run.phase == .queued ? tr("JS · waiting for the run in progress") : tr("JS · {1}", "\(run.title)"))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text("\(min(run.finishedFiles.count, run.fileCount)) / \(run.fileCount) files")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(min(run.finishedFiles.count, run.fileCount)), total: Double(max(run.fileCount, 1)))
                        .progressViewStyle(.linear)
                        .tint(.green)
                        .frame(maxWidth: 260)
                }
            case .finished(let status):
                E2EVerdict(status: status)
                HStack(spacing: 6) {
                    let passed = run.outcomes.filter { $0.status == .passed }.count
                    let failed = run.outcomes.filter { $0.status == .failed }.count
                    let pending = run.outcomes.filter { $0.status == .pending }.count
                    CountPill(passed, "passed", systemImage: "checkmark", color: .green)
                    if failed > 0 { CountPill(failed, "failed", systemImage: "xmark", color: .red) }
                    if pending > 0 { CountPill(pending, tr("skipped or todo"), systemImage: "forward", color: .gray) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("JS · {1}", "\(run.title)")).font(.callout).lineLimit(1)
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var caption: String {
        var parts = [run.framework.displayName]
        if let d = run.duration { parts.append(d.formatted(.units(allowed: [.minutes, .seconds, .milliseconds], width: .narrow, maximumUnitCount: 2).locale(Localization.locale))) }
        if let c = run.lineCoverage { parts.append(String(format: "coverage %.1f%%", c * 100)) }
        if let detail = run.detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }
}

/// Run bar status of a Playwright run: tests done (live), then the verdict.
private struct PlaywrightRunStatus: View {
    let run: PlaywrightRunState

    var body: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            switch run.phase {
            case .queued, .running:
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text(run.phase == .queued ? tr("E2E · waiting for the run in progress") : tr("E2E · ") + (run.current ?? tr("starting Playwright…")))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let total = run.total {
                            Text("\(run.finished) / \(total)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: Double(run.finished), total: Double(max(run.total ?? 1, 1)))
                        .progressViewStyle(.linear)
                        .tint(run.failed == 0 ? Color.green : Color.red)
                        .frame(maxWidth: 260)
                }
            case .finished(let status):
                E2EVerdict(status: status)
                HStack(spacing: 6) {
                    let passed = run.outcomes.filter { $0.status == .passed }.count
                    let failed = run.outcomes.filter { $0.status == .failed }.count
                    let pending = run.outcomes.filter { $0.status == .pending }.count
                    CountPill(passed, "passed", systemImage: "checkmark", color: .green)
                    if failed > 0 { CountPill(failed, "failed", systemImage: "xmark", color: .red) }
                    if pending > 0 { CountPill(pending, "skipped", systemImage: "forward", color: .gray) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("E2E · {1}", "\(run.title)")).font(.callout).lineLimit(1)
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var caption: String {
        var parts = ["Playwright"]
        if let d = run.duration { parts.append(d.formatted(.units(allowed: [.minutes, .seconds], width: .narrow).locale(Localization.locale))) }
        if let detail = run.detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }
}

/// Verdict of a Cypress / Vitest / Jest run.
private struct E2EVerdict: View {
    let status: E2ERun.Status

    var body: some View {
        let (text, color, symbol): (String, Color, String) = switch status {
        case .passed: (tr("Passed"), .green, "checkmark.circle.fill")
        case .failed: (tr("Failed"), .red, "xmark.circle.fill")
        case .cancelled: (tr("Stopped"), .gray, "stop.circle.fill")
        case .couldNotRun: (tr("Could not run"), .orange, "exclamationmark.triangle.fill")
        }
        Label(text, systemImage: symbol)
            .font(.title3.weight(.bold))
            .foregroundStyle(color)
    }
}

// MARK: - Tree rows

/// One row of the flattened tree: indentation, disclosure chevron and label.
private struct TestTreeRow: View {
    let node: TestTreeNode
    let depth: Int
    let session: ProjectSession
    @Binding var expanded: Set<String>
    let forceExpanded: Bool

    var body: some View {
        HStack(spacing: 2) {
            Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
            if node.children != nil {
                Button {
                    if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(forceExpanded)
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            TestNodeLabel(node: node, status: session.status(of: node),
                          outcomes: node.test.map { session.outcomes(of: $0) } ?? [], tags: session.tags(on: node.id))
        }
    }

    private var isOpen: Bool { forceExpanded || expanded.contains(node.id) }
}

private struct TestNodeLabel: View {
    let node: TestTreeNode
    let status: TestStatus
    /// Latest results of a test (one per data set).
    let outcomes: [TestOutcome]
    /// Tags put on this node.
    var tags: [TestTag] = []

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
                    ForEach(tags) { Tag(text: $0.name, color: Color(hex: $0.colorHex), systemImage: "tag.fill") }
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
                .help(tr("Runs once per data set"))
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
    var systemImage: String?

    var body: some View {
        HStack(spacing: 2) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.13), in: Capsule())
    }
}
