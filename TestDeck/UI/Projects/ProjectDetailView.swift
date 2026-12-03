import DeckDesign
import DeckGit
import SwiftUI
import TestDeckKit

/// Pages of a project, switched from the toolbar (like LaraDeck's dashboard screens).
enum ProjectSection: String, CaseIterable, Identifiable {
    case overview, tests, history, coverage, quality, configurations, environments
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: tr("Overview")
        case .tests: tr("Tests")
        case .history: tr("History")
        case .coverage: tr("Coverage")
        case .quality: tr("Quality")
        case .configurations: tr("Configurations")
        case .environments: tr("Environments")
        }
    }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .tests: "checklist"
        case .history: "clock.arrow.circlepath"
        case .coverage: "chart.bar.doc.horizontal"
        case .quality: "checkmark.seal"
        case .configurations: "list.bullet.rectangle"
        case .environments: "server.rack"
        }
    }
}

/// Project page. Header as in LaraDeck's `ProjectDashboardView` (name, git badge, path,
/// actions), then the selected section: Overview (discovery) or Tests (Test Explorer).
struct ProjectDetailView: View {
    let project: Project
    @Binding var section: ProjectSection
    @Environment(AppState.self) private var appState
    @State private var nameEdit: NameEditTarget?
    @State private var removing: Project?
    @State private var git: GitState = .loading
    @State private var editingColor = false
    @State private var showWizard = false

    private var session: ProjectSession { appState.session(for: project) }
    private var report: DiscoveryReport? { session.report }

    enum GitState: Equatable {
        case loading
        case notARepository
        case loaded(GitSnapshot)
    }

    /// Sections without content in this project (none at the moment).
    private var hiddenSections: Set<ProjectSection> { [] }

    /// The section shown: the chosen one, or Overview when it is hidden here. The choice is
    /// kept for the projects where it exists.
    private var visibleSection: ProjectSection { hiddenSections.contains(section) ? .overview : section }

    var body: some View {
        Group {
            switch visibleSection {
            case .overview: overview
            case .coverage:
                VStack(alignment: .leading, spacing: 0) {
                    header(compact: true)
                        .padding([.horizontal, .top], DeckMetrics.pagePadding)
                        .padding(.bottom, DeckMetrics.spacingL)
                    activity.padding(.horizontal, DeckMetrics.pagePadding).padding(.bottom, DeckMetrics.spacingM)
                    CoverageView(project: project, session: session)
                }
            case .quality:
                VStack(alignment: .leading, spacing: 0) {
                    header(compact: true)
                        .padding([.horizontal, .top], DeckMetrics.pagePadding)
                        .padding(.bottom, DeckMetrics.spacingL)
                    activity.padding(.horizontal, DeckMetrics.pagePadding).padding(.bottom, DeckMetrics.spacingM)
                    QualityView(project: project, session: session)
                }
            case .configurations:
                pinnedHeaderPage {
                    activity
                    ConfigurationsView(project: project, session: session)
                }
            case .environments:
                pinnedHeaderPage {
                    EnvironmentsView(project: project, session: session)
                }
            case .history:
                VStack(alignment: .leading, spacing: 0) {
                    header(compact: true)
                        .padding([.horizontal, .top], DeckMetrics.pagePadding)
                        .padding(.bottom, DeckMetrics.spacingL)
                    activity.padding(.horizontal, DeckMetrics.pagePadding).padding(.bottom, DeckMetrics.spacingM)
                    HistoryView(project: project, session: session)
                }
            case .tests:
                VStack(alignment: .leading, spacing: 0) {
                    header(compact: true)
                        .padding([.horizontal, .top], DeckMetrics.pagePadding)
                        .padding(.bottom, DeckMetrics.spacingL)
                    if project.folderExists {
                        TestExplorerView(project: project, session: session) { showWizard = true }
                    } else {
                        missingFolderBanner.padding(.horizontal, DeckMetrics.pagePadding)
                        Spacer()
                    }
                }
            }
        }
        .task(id: project.path) {
            async let scan: Void = session.refresh()
            await loadGit()
            await scan
        }
        .projectEditing(nameEdit: $nameEdit, removing: $removing, appState: appState)
        // Any page can start a run (Tests, Configurations, History): the confirmation lives here.
        .sheet(isPresented: $showWizard) {
            SetupWizardSheet(project: project, session: session)
        }
        .sheet(item: Binding(get: { session.pendingConfirmation }, set: { session.pendingConfirmation = $0 })) { pending in
            DatabaseGuardSheet(pending: pending, session: session)
        }
    }

    /// Progress / result of runs started from pages other than Tests.
    private var activity: some View {
        RunActivityBanner(session: session) { section = .tests }
    }

    private var missingFolderBanner: some View {
        NoticeBanner(tone: .warning, message: "The folder \(project.path) no longer exists. It may have been moved or deleted. Remove the project or add the folder again from its new location.")
    }

    /// Header (name, tabs) fixed at the top, content scrolling below it.
    private func pinnedHeaderPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(compact: true)
                .padding([.horizontal, .top], DeckMetrics.pagePadding)
                .padding(.bottom, DeckMetrics.spacingM)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: DeckMetrics.spacingXL) {
                    content()
                }
                .padding(DeckMetrics.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.horizontal, .top], DeckMetrics.pagePadding)
                .padding(.bottom, DeckMetrics.spacingM)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: DeckMetrics.spacingXL) {
                    activity
                    if !project.folderExists {
                        missingFolderBanner
                    } else if let report {
                        DashboardView(project: project, session: session) { section = .tests }
                        HStack {
                            Text(tr("Project setup"))
                                .font(.title2.weight(.semibold))
                            Spacer()
                            Button {
                                showWizard = true
                            } label: {
                                Label(tr("Configuration Wizard…"), systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.deckOutline(accent: DeckStyle.accent))
                            .help(tr("Install a test framework or Cypress, set a safe test database, coverage and a diagnostic test"))
                        }
                        .padding(.top, DeckMetrics.spacingS)
                        ProblemsSection(issues: report.issues)
                        // Cards of different heights, packed in columns without gaps.
                        MasonryLayout(minColumnWidth: 360) {
                            DiscoverySections(report: report, pintCheck: session.latestPintCheck, phpstanRun: session.latestPHPStan)
                            repositorySection
                        }
                    } else {
                        HStack(spacing: DeckMetrics.spacingS) {
                            ProgressView().controlSize(.small)
                            Text(tr("Scanning project…")).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(DeckMetrics.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Header

    private var header: some View { header(compact: false) }

    /// `compact`: name, badges and rescan only (Tests page, where the tree needs the room).
    private func header(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack(alignment: .center, spacing: DeckMetrics.spacingS) {
                Button { editingColor = true } label: {
                    ProjectAvatar(name: project.name, colorHex: project.colorHex, seed: project.path, size: compact ? 30 : 38)
                }
                .buttonStyle(.plain)
                .help(tr("Change the project name and color"))
                .popover(isPresented: $editingColor, arrowEdge: .bottom) {
                    ProjectAvatarColorPicker(name: project.name, seed: project.path, colorHex: project.colorHex,
                                             onRename: { name in
                                                 guard let id = project.id else { return }
                                                 appState.perform { try $0.renameProject(id, to: name) }
                                             }) { hex in
                        guard let id = project.id else { return }
                        appState.perform { try $0.setColor(id, hex) }
                    }
                }
                Text(project.name)
                    .font(.largeTitle.bold())
                    .lineLimit(1)
                if case .loaded(let snapshot) = git, let ref = snapshot.displayRef {
                    GitBranchBadge(branch: ref, dirty: snapshot.isDirty)
                }
                Button {
                    guard let id = project.id else { return }
                    appState.perform { try $0.setFavorite(id, !project.isFavorite) }
                } label: {
                    Image(systemName: project.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(project.isFavorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(project.isFavorite ? tr("Remove from Favorites") : tr("Add to Favorites"))
                .accessibilityLabel(project.isFavorite ? tr("Remove from Favorites") : tr("Add to Favorites"))
                Spacer()
                if let report {
                    Text(tr("Scanned {1}", "\(report.scannedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Localization.locale)))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        async let scan: Void = session.refresh()
                        await loadGit()
                        await scan
                    }
                } label: {
                    Label(tr("Rescan"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.deckOutline(compact: true))
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(session.isScanning || !project.folderExists)
                .help(tr("Read the project files again (nothing is executed)"))
                Menu {
                    ProjectContextMenu(project: project, nameEdit: $nameEdit, removing: $removing)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr("More actions"))
            }
            if !compact {
                HStack(spacing: DeckMetrics.spacingS) {
                    PathLinkButton(path: project.path, lineLimit: 1)
                    Spacer(minLength: DeckMetrics.spacingL)
                    Group {
                        Button {
                            ExternalApps.revealInFinder(project.url)
                        } label: {
                            Label(tr("Finder"), systemImage: "folder")
                        }
                        if let terminal = ExternalApps.preferredTerminal {
                            Button { open(with: terminal) } label: { Label(terminal.name, systemImage: "terminal") }
                        }
                        if let editor = ExternalApps.preferredEditor {
                            Button { open(with: editor) } label: { Label(editor.name, systemImage: "chevron.left.forwardslash.chevron.right") }
                        }
                    }
                    .buttonStyle(.deckOutline(compact: true))
                    .disabled(!project.folderExists)
                }
            }
            SectionTabs(selection: Binding(get: { visibleSection }, set: { section = $0 }), hidden: hiddenSections)
                .padding(.top, DeckMetrics.spacingXS)
        }
    }

    // MARK: Repository

    private var repositorySection: some View {
        DetailSection(tr("Repository")) {
            Button {
                Task { await loadGit() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.deckIcon())
            .help(tr("Refresh"))
            .disabled(git == .loading)
        } content: {
            switch git {
            case .loading:
                HStack(spacing: DeckMetrics.spacingS) {
                    ProgressView().controlSize(.small)
                    Text(tr("Reading git…")).foregroundStyle(.secondary)
                }
                .detailRow()
            case .notARepository:
                Text(tr("Not a git repository."))
                    .foregroundStyle(.secondary)
                    .detailRow()
            case .loaded(let s):
                row(tr("Branch"), s.branch ?? tr("Detached HEAD"))
                row(tr("Commit"), s.shortSHA ?? tr("No commits yet"), monospaced: s.sha != nil, copy: s.sha)
                row(tr("Local changes"), Self.summary(s.changes))
                if s.root != project.path {
                    row(tr("Repository root"), (s.root as NSString).abbreviatingWithTildeInPath)
                }
            }
        }
    }

    private func row(_ title: String, _ value: String, monospaced: Bool = false, copy: String? = nil) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(monospaced ? .body.monospaced() : .body)
                .textSelection(.enabled)
            if let copy {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copy, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help(tr("Copy full SHA"))
            }
        }
        .detailRow()
    }

    /// "None", or e.g. "12 files — 9 modified, 3 untracked".
    static func summary(_ changes: [GitFileChange]) -> String {
        guard !changes.isEmpty else { return tr("None") }
        let counts = Dictionary(grouping: changes, by: \.kind).mapValues(\.count)
        let order: [GitFileChange.Kind] = [.modified, .added, .deleted, .renamed, .copied, .untracked, .conflicted, .typeChanged, .other]
        let parts = order.compactMap { kind in counts[kind].map { "\($0) \(kind.label)" } }
        return "\(changes.count) \(changes.count == 1 ? "file" : "files") — \(parts.joined(separator: ", "))"
    }

    private func loadGit() async {
        git = .loading
        guard project.folderExists else { git = .notARepository; return }
        let service = await GitService.resolved()
        if let snapshot = await service.snapshot(at: project.path) {
            git = .loaded(snapshot)
        } else {
            git = .notARepository
        }
    }

    private func open(with app: ExternalApp) {
        Task {
            do { try await ExternalApps.open(project.url, with: app) }
            catch { appState.show(.error, tr("Could not open {1}: {2}", "\(app.name)", "\(error.localizedDescription)")) }
        }
    }
}

private extension GitFileChange.Kind {
    var label: String {
        switch self {
        case .modified: "modified"
        case .added: "added"
        case .deleted: "deleted"
        case .renamed: "renamed"
        case .copied: "copied"
        case .untracked: "untracked"
        case .conflicted: "conflicted"
        case .typeChanged: tr("type changed")
        case .other: "other"
        }
    }
}
