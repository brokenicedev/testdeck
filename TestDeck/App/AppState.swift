import AppKit
import DeckDesign
import DeckProcess
import Foundation
import Observation
import TestDeckKit

/// Short message shown at the top of the detail area (errors, confirmations).
struct AppNotice: Identifiable, Equatable {
    let id = UUID()
    var tone: NoticeBanner.Tone
    var message: String
}

/// Root store shared by every window, injected with `.environment(appState)` (same pattern as
/// LaraDeck's `AppState`). Services are created here; feature state is added step by step.
@MainActor
@Observable
final class AppState {
    let paths: AppPaths
    let projectStore: ProjectStore?
    let profileStore: ProfileStore?
    let historyStore: HistoryStore?
    let configurationStore: RunConfigurationStore?
    let tagStore: TestTagStore?
    let coverageStore: CoverageStore?
    let qualityStore: QualityStore?
    let e2eStore: E2EStore?
    let runtime = RuntimeResolver.shared
    let engine = ExecutionEngine()

    /// Projects and groups, kept in sync with the database.
    private(set) var library = ProjectLibrary()
    /// Shown as a banner when TestDeck cannot open its own data.
    private(set) var startupError: String?
    private(set) var notice: AppNotice?
    /// Set after projects are added, so the window can select the new one.
    private(set) var lastAddedProjectID: Int64?
    @ObservationIgnored private var sessions: [Int64: ProjectSession] = [:]
    /// Bumped when a session is created, so views listing the sessions' runs refresh.
    private(set) var sessionsVersion = 0
    /// Interface language (Settings › General). Views rebuild on change through `.id(language)`.
    var language: AppLanguage = AppLocalization.savedLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: AppLocalization.languageKey)
            Localization.language = language
        }
    }
    /// Projects with Watch Mode on (sidebar indicator).
    private(set) var watchingProjects: Set<Int64> = []

    init(paths: AppPaths = .standard) {
        AppLocalization.start()
        self.paths = paths
        var store: ProjectStore?
        var profiles: ProfileStore?
        var history: HistoryStore?
        var configurations: RunConfigurationStore?
        var tags: TestTagStore?
        var coverage: CoverageStore?
        var quality: QualityStore?
        var e2e: E2EStore?
        do {
            try paths.prepare()
            let database = try AppDatabase.open(at: paths.database)
            store = ProjectStore(database: database)
            profiles = ProfileStore(database: database)
            history = HistoryStore(database: database)
            configurations = RunConfigurationStore(database: database)
            tags = TestTagStore(database: database)
            coverage = CoverageStore(database: database)
            quality = QualityStore(database: database)
            e2e = E2EStore(database: database)
        } catch {
            startupError = tr("TestDeck cannot open its data in {1}: {2}", "\(paths.root.path)", "\(error.localizedDescription)")
        }
        projectStore = store
        profileStore = profiles
        historyStore = history
        configurationStore = configurations
        tagStore = tags
        coverageStore = coverage
        qualityStore = quality
        e2eStore = e2e
        if let store { observe(store) }
    }

    private func observe(_ store: ProjectStore) {
        Task { [weak self] in
            do {
                for try await library in store.observeLibrary() {
                    self?.library = library
                    // Sessions need the settings their runs are judged with.
                    for (id, session) in self?.sessions ?? [:] {
                        guard let p = library.project(id: id) else { continue }
                        session.gateRules = p.gateRules ?? .defaults
                        session.coverageThreshold = p.coverageThreshold
                    }
                }
            } catch {
                self?.startupError = tr("Cannot read projects: {1}", "\(error.localizedDescription)")
            }
        }
    }

    // MARK: Notices

    func show(_ tone: NoticeBanner.Tone, _ message: String) {
        let notice = AppNotice(tone: tone, message: message)
        self.notice = notice
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(tone == .error ? 8 : 4))
            if self?.notice?.id == notice.id { self?.notice = nil }
        }
    }

    func dismissNotice() {
        notice = nil
    }

    /// Runs a store operation, turning errors into a notice.
    func perform(_ action: (ProjectStore) throws -> Void) {
        guard let projectStore else { return }
        do {
            try action(projectStore)
        } catch {
            show(.error, error.localizedDescription)
        }
    }

    // MARK: Projects

    /// Folder picker (⌘O, "+" menu, empty state).
    func chooseAndAddProjects() {
        let panel = NSOpenPanel()
        panel.title = tr("Add Project")
        panel.prompt = tr("Add")
        panel.message = tr("Choose one or more project folders. TestDeck only reads them.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addProjects(panel.urls)
    }

    /// Adds folders (picker or drag and drop). Files that are not folders are reported.
    func addProjects(_ urls: [URL]) {
        guard let projectStore, !urls.isEmpty else { return }
        var added: [Project] = []
        var failures: [String] = []
        for url in urls {
            do {
                added.append(try projectStore.addProject(at: url))
            } catch {
                failures.append(url.lastPathComponent)
            }
        }
        if let last = added.last?.id { lastAddedProjectID = last }
        if !failures.isEmpty {
            show(.error, tr("Not a folder: {1}. Drop or choose project folders.", "\(failures.joined(separator: ", "))"))
        } else if added.count > 1 {
            show(.success, tr("Added {1} projects.", "\(added.count)"))
        }
    }

    /// Discovery state of a project, created on first use and kept while the app runs.
    func session(for project: Project) -> ProjectSession {
        let id = project.id ?? 0
        if let existing = sessions[id] { return existing }
        let session = ProjectSession(project: project, profileStore: profileStore, historyStore: historyStore,
                                     configurationStore: configurationStore, coverageStore: coverageStore, qualityStore: qualityStore, e2eStore: e2eStore,
                                     tagStore: tagStore, runtime: runtime, engine: engine, paths: paths)
        session.onWatchingChanged = { [weak self] on in
            if on { self?.watchingProjects.insert(id) } else { self?.watchingProjects.remove(id) }
        }
        sessions[id] = session
        // Not during the view update that asked for the session.
        Task { @MainActor [weak self] in self?.sessionsVersion += 1 }
        return session
    }

    /// The session of a project, only if it was already opened (it never starts a scan).
    func existingSession(_ id: Int64) -> ProjectSession? {
        _ = sessionsVersion
        return sessions[id]
    }

    /// Projects with a run in progress, in sidebar order.
    var activeRuns: [(project: Project, activity: RunActivity)] {
        _ = sessionsVersion
        return library.projects.compactMap { project in
            guard let id = project.id, let activity = sessions[id]?.activity else { return nil }
            return (project, activity)
        }
    }

    func setCoverageThreshold(_ project: Project, _ value: Double?) {
        guard let id = project.id else { return }
        perform { try $0.setCoverageThreshold(id, value) }
    }

    func setGateRules(_ project: Project, _ rules: QualityGateRules) {
        guard let id = project.id else { return }
        perform { try $0.setGateRules(id, rules) }
    }

    func markOpened(_ project: Project) {
        guard let id = project.id else { return }
        perform { try $0.markOpened(id) }
    }
}
