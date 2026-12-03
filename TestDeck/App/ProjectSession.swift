import DeckGit
import DeckProcess
import Foundation
import Observation
import TestDeckKit

/// Per-project state shared by the project's pages: discovery report, test catalog,
/// execution profiles and their last validation. Scans only read files; validation runs
/// the profile's PHP / Docker with a probe that never loads project code.
@MainActor
@Observable
final class ProjectSession {
    let projectID: Int64
    let projectName: String
    private(set) var root: URL
    private(set) var report: DiscoveryReport?
    private(set) var catalog: TestCatalog?
    /// Tests that reset or wipe the database (RefreshDatabase…), for the database guard.
    private(set) var databaseUsage: DatabaseUsage?
    /// Packages symlinked into vendor/ (their real paths appear in reports).
    private(set) var vendorLinks: [PathMapper.Link] = []
    /// Cypress specs, nil when the project has no Cypress config.
    private(set) var cypress: CypressCatalog?
    /// Vitest / Jest test files, nil when the project uses neither.
    private(set) var jsUnit: JSUnitCatalog?
    /// Playwright tests, nil when the project has no playwright.config.
    private(set) var playwright: PlaywrightCatalog?
    /// Whether the app under test answers at the Cypress baseUrl.
    var baseURLState: BaseURLState = .unknown
    private(set) var isScanning = false
    private(set) var lastScan: Date?

    private(set) var profiles: [ExecutionProfile] = []
    private(set) var validations: [Int64: ValidationResult] = [:]
    private(set) var validating: Set<Int64> = []

    /// Runs started in this session, newest last (persisted history arrives in step 11).
    private(set) var runs: [TestRunState] = []
    var currentRun: TestRunState? { runs.last }
    var isRunning: Bool { runs.contains { $0.isActive } }
    /// A run waiting for the user to confirm a dangerous database configuration.
    var pendingConfirmation: PendingRun?

    /// What to run: one scope, or a saved configuration.
    enum RunTarget {
        case scope(RunScope)
        case configuration(RunConfiguration)
    }

    struct PendingRun: Identifiable {
        let id = UUID()
        let target: RunTarget
        var coverage = false
        let verdict: DatabaseGuard.Verdict
        let profile: ExecutionProfile
    }

    // MARK: Watch Mode (ProjectSession+Watch.swift)

    /// Watch Mode is on: related tests run again when files change. Off at every launch.
    var isWatching = false
    var watchStrategy: WatchStrategy {
        didSet { UserDefaults.standard.set(watchStrategy.rawValue, forKey: "watchStrategy.\(projectID)") }
    }
    /// Last thing Watch Mode did, for the status line.
    var watchActivity: WatchActivity?
    /// Changes seen while a run was going, run when it ends.
    @ObservationIgnored var pendingWatchChanges: [(path: String, kind: WatchChangeKind)] = []
    @ObservationIgnored var fileWatcher: FileWatcher?
    @ObservationIgnored var fileWatchTask: Task<Void, Never>?
    @ObservationIgnored var watchedPaths: [String] = []
    @ObservationIgnored var onWatchingChanged: ((Bool) -> Void)?
    @ObservationIgnored var changeBuffer: [String] = []
    @ObservationIgnored var changeDebounce: Task<Void, Never>?

    // MARK: Pipelines (ProjectSession+Pipeline.swift)

    /// The pipeline running, or the last one of this session.
    var pipelineRun: PipelineRunState?
    /// Test runs already saved to the history (a pipeline waits for its run to be saved).
    @ObservationIgnored var savedRunIDs: Set<UUID> = []

    // MARK: Quality Gate (ProjectSession+Gate.swift)

    /// The project's rules and coverage threshold (kept in sync by AppState).
    var gateRules: QualityGateRules
    var coverageThreshold: Double?

    // MARK: Code quality (ProjectSession+Quality.swift)

    /// Pint run started in this session (running or last one).
    var pintRun: QualityRunState?
    /// Latest stored Pint check (survives restarts).
    var latestPintCheck: QualityRun?
    /// PHPStan analysis started in this session (running or last one).
    var phpstanRun: PHPStanRunState?
    /// Latest stored PHPStan analysis (survives restarts).
    var latestPHPStan: QualityRun?
    @ObservationIgnored var phpstanObservation: Task<Void, Never>?
    @ObservationIgnored let qualityStore: QualityStore?
    @ObservationIgnored let e2eStore: E2EStore?
    /// The Cypress run in progress or the last one of this session.
    var cypressRun: CypressRunState?
    /// The Vitest / Jest run in progress or the last one of this session.
    var jsUnitRun: JSUnitRunState?
    /// Latest result of every Vitest / Jest test (across runs, restored from the store).
    var jsUnitResults: [String: CypressOutcome] = [:]
    /// The Playwright run in progress or the last one of this session.
    var playwrightRun: PlaywrightRunState?
    /// Latest result of every Playwright test (across runs, restored from the store).
    var playwrightResults: [String: CypressOutcome] = [:]
    /// Coverage of the Vitest / Jest runs (newest first).
    var jsCoverageSummaries: [CoverageSummary] = []
    /// `npm install` (or the project's manager) started from the Cypress strip.
    var nodeInstall: NodeInstallState = .idle
    /// Latest result of every Cypress test (across runs, restored from the store).
    var cypressResults: [String: CypressOutcome] = [:]
    /// Where the specs that reset the database write (re-checked after each scan and run).
    var cypressEnvironment: CypressEnvironmentCheck?
    @ObservationIgnored var qualityObservation: Task<Void, Never>?

    /// Saved run configurations of the project.
    private(set) var configurations: [RunConfiguration] = []

    /// Latest known status / outcomes of each test, across this session's runs.
    private(set) var board = TestStatusBoard()

    /// Status of a tree node: its own (test) or the aggregate of its tests (containers).
    func status(of node: TestTreeNode) -> TestStatus {
        if node.isE2E {
            if let test = node.test { return cypressStatus(test) }
            return TestStatusBoard.aggregate(node.tests.map(cypressStatus))
        }
        if node.isJSUnit {
            if let test = node.test { return jsUnitStatus(test) }
            return TestStatusBoard.aggregate(node.tests.map(jsUnitStatus))
        }
        if node.isPlaywright {
            if let test = node.test { return playwrightStatus(test) }
            return TestStatusBoard.aggregate(node.tests.map(playwrightStatus))
        }
        if let test = node.test { return board[test.id] }
        return board.status(of: node.tests)
    }

    /// Status of a test of any framework (Cypress tests come from the Cypress results).
    func status(of test: DiscoveredTest) -> TestStatus {
        switch test.style {
        case .cypress: cypressStatus(test)
        case .jsUnit: jsUnitStatus(test)
        case .playwright: playwrightStatus(test)
        default: board[test.id]
        }
    }

    /// Latest results of a test, for the tree rows.
    func outcomes(of test: DiscoveredTest) -> [TestOutcome] {
        if test.style == .cypress { return cypressResults[test.id].map { [$0.testOutcome] } ?? [] }
        if test.style == .jsUnit { return jsUnitResults[test.id].map { [$0.testOutcome] } ?? [] }
        if test.style == .playwright { return playwrightResults[test.id].map { [$0.testOutcome] } ?? [] }
        return board.outcomes[test.id] ?? []
    }

    /// A PHP or a Cypress run is in progress.
    var isAnyRunActive: Bool {
        isRunning || cypressRun?.isActive == true || jsUnitRun?.isActive == true || playwrightRun?.isActive == true
    }

    /// Root as the last run's process saw it, to map stack frames back to local files.
    var processRoot: String { currentRun?.processRoot ?? root.path }

    /// Maps reported paths (container paths, symlinked packages) to project paths.
    var pathMapper: PathMapper { PathMapper(processRoot: processRoot, localRoot: root.path, links: vendorLinks) }

    /// Tests whose latest result is failed or error.
    var failedTests: [DiscoveredTest] {
        board.failed(in: catalog?.suites.flatMap(\.tests) ?? [])
    }

    @ObservationIgnored private let cache = TestDiscoveryCache()
    @ObservationIgnored private let profileStore: ProfileStore?
    @ObservationIgnored let runtime: RuntimeResolver
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored let engine: ExecutionEngine
    @ObservationIgnored let paths: AppPaths
    @ObservationIgnored let historyStore: HistoryStore?
    @ObservationIgnored let configurationStore: RunConfigurationStore?
    @ObservationIgnored let coverageStore: CoverageStore?
    @ObservationIgnored private var coverageObservation: Task<Void, Never>?
    @ObservationIgnored private var jsCoverageObservation: Task<Void, Never>?
    /// Stored coverage reports, newest first.
    private(set) var coverageSummaries: [CoverageSummary] = []
    @ObservationIgnored private var configurationObservation: Task<Void, Never>?
    @ObservationIgnored let tagStore: TestTagStore?
    @ObservationIgnored private var tagObservation: Task<Void, Never>?
    /// The project's tags with the Test Explorer nodes they were put on.
    private(set) var tags: [TaggedNodes] = []

    /// Runs kept per project (Settings › General).
    static let keepRunsKey = "historyKeepRuns"

    init(project: Project, profileStore: ProfileStore?, historyStore: HistoryStore?, configurationStore: RunConfigurationStore?,
         coverageStore: CoverageStore?, qualityStore: QualityStore? = nil, e2eStore: E2EStore? = nil, tagStore: TestTagStore? = nil, runtime: RuntimeResolver, engine: ExecutionEngine, paths: AppPaths) {
        projectID = project.id ?? 0
        projectName = project.name
        root = project.url
        gateRules = project.gateRules ?? .defaults
        coverageThreshold = project.coverageThreshold
        watchStrategy = WatchStrategy(rawValue: UserDefaults.standard.string(forKey: "watchStrategy.\(projectID)") ?? "") ?? .related
        self.profileStore = profileStore
        self.historyStore = historyStore
        self.configurationStore = configurationStore
        self.coverageStore = coverageStore
        self.qualityStore = qualityStore
        self.e2eStore = e2eStore
        self.tagStore = tagStore
        self.runtime = runtime
        self.engine = engine
        self.paths = paths
        if let profileStore {
            let id = projectID
            observation = Task { [weak self] in
                let values = profileStore.observeProfiles(projectId: id)
                do {
                    for try await profiles in values { self?.profiles = profiles }
                } catch {}
            }
        }
        restoreFromHistory()
        if let latest = try? e2eStore?.latestOutcomes(projectId: projectID) { cypressResults = latest }
        if let latest = try? e2eStore?.latestOutcomes(projectId: projectID, framework: "playwright") { playwrightResults = latest }
        if let qualityStore {
            let id = projectID
            qualityObservation = Task { [weak self] in
                do {
                    for try await run in qualityStore.observeLatestCheck(projectId: id) { self?.latestPintCheck = run }
                } catch {}
            }
            phpstanObservation = Task { [weak self] in
                do {
                    for try await run in qualityStore.observeLatestCheck(projectId: id, tool: PHPStanCommand.tool) { self?.latestPHPStan = run }
                } catch {}
            }
        }
        if let coverageStore {
            let id = projectID
            coverageObservation = Task { [weak self] in
                do {
                    for try await list in coverageStore.observeSummaries(projectId: id) { self?.coverageSummaries = list }
                } catch {}
            }
            jsCoverageObservation = Task { [weak self] in
                do {
                    for try await list in coverageStore.observeSummaries(projectId: id, language: "js") { self?.jsCoverageSummaries = list }
                } catch {}
            }
        }
        if let configurationStore {
            let id = projectID
            configurationObservation = Task { [weak self] in
                do {
                    for try await list in configurationStore.observe(projectId: id) { self?.configurations = list }
                } catch {}
            }
        }
        if let tagStore {
            let id = projectID
            tagObservation = Task { [weak self] in
                do {
                    for try await list in tagStore.observe(projectId: id) { self?.tags = list }
                } catch {}
            }
        }
    }

    deinit {
        qualityObservation?.cancel()
        phpstanObservation?.cancel()
        fileWatchTask?.cancel()
        observation?.cancel()
        configurationObservation?.cancel()
        coverageObservation?.cancel()
        jsCoverageObservation?.cancel()
    }

    /// Last known result of every test, so statuses and "Run Failed" survive a restart.
    private func restoreFromHistory() {
        guard board.isEmpty, let latest = try? historyStore?.latestOutcomes(projectId: projectID), !latest.isEmpty else { return }
        board.restore(latest)
    }

    var defaultProfile: ExecutionProfile? { profiles.first(where: \.isDefault) ?? profiles.first }

    /// Re-reads the project. `ifOlderThan` skips the scan when the last one is recent
    /// (used when the app becomes active).
    func refresh(ifOlderThan interval: TimeInterval? = nil) async {
        if let interval, let lastScan, Date().timeIntervalSince(lastScan) < interval { return }
        guard !isScanning, FileManager.default.fileExists(atPath: root.path) else { return }
        isScanning = true
        let root = root
        let cache = cache
        let (report, catalog, usage, links, cypress, jsUnit, playwright) = await Task.detached(priority: .userInitiated) {
            let report = ProjectScanner.scan(root)
            let catalog = TestDiscovery.discover(root: root, report: report, cache: cache)
            let cypress = report.framework(.cypress) == nil ? nil
                : CypressConfig.load(root: root).map { CypressCatalog.discover(root: root, config: $0) }
            let jsUnit = JSUnitFramework.detect(report).map {
                JSUnitCatalog.discover(root: root, config: JSUnitConfig.load(root: root, framework: $0))
            }
            let playwright = report.framework(.playwright) == nil ? nil
                : PlaywrightConfig.load(root: root).map { PlaywrightCatalog.discover(root: root, config: $0) }
            return (report, catalog, DatabaseUsageScanner.scan(root: root, catalog: catalog), PathMapper.vendorLinks(in: root),
                    cypress, jsUnit, playwright)
        }.value
        let frameworkChanged = self.jsUnit?.framework != jsUnit?.framework
        self.cypress = cypress
        self.jsUnit = jsUnit
        self.playwright = playwright
        if frameworkChanged { restoreJSUnit() }
        cypressEnvironment = cypress.map { CypressEnvironmentCheck.inspect(root: root, catalog: $0) }
        vendorLinks = links
        self.report = report
        self.catalog = catalog
        databaseUsage = usage
        lastScan = Date()
        isScanning = false
        await addSuggestedProfilesIfNeeded(report)
        updateFileWatcher()
    }

    /// First time a project is scanned: create the environments TestDeck can see
    /// (Sail / Compose / local PHP). The user can edit or delete them.
    private func addSuggestedProfilesIfNeeded(_ report: DiscoveryReport) async {
        guard let profileStore, (try? profileStore.profiles(projectId: projectID))?.isEmpty == true else { return }
        let php = await runtime.resolve("php")
        let suggestions = ProfileSuggestions.suggest(for: report, projectId: projectID, root: root, localPHP: php)
        _ = try? profileStore.insertSuggestionsIfEmpty(suggestions, projectId: projectID)
    }

    // MARK: Profiles

    func save(_ profile: ExecutionProfile) throws {
        guard let profileStore else { return }
        let saved = try profileStore.save(profile)
        if let id = saved.id { validations[id] = nil }
    }

    func makeDefault(_ profile: ExecutionProfile) throws {
        guard let id = profile.id else { return }
        try profileStore?.makeDefault(id)
    }

    func delete(_ profile: ExecutionProfile) throws {
        guard let id = profile.id else { return }
        try profileStore?.delete(id)
        validations[id] = nil
    }

    func commandBuilder(for profile: ExecutionProfile) async -> CommandBuilder {
        CommandBuilder(root: root, profile: profile, dockerPath: await runtime.resolve("docker"),
                       baseEnvironment: await runtime.loginShellEnvironment())
    }

    func validate(_ profile: ExecutionProfile) async {
        guard let id = profile.id, !validating.contains(id) else { return }
        validating.insert(id)
        let result = await EnvironmentValidator.validate(
            profile: profile, root: root, report: report,
            dockerPath: await runtime.resolve("docker"), baseEnvironment: await runtime.loginShellEnvironment())
        validations[id] = result
        validating.remove(id)
    }

    // MARK: Running tests

    enum RunError: LocalizedError {
        case notScanned, noRunner, noProfile
        var errorDescription: String? {
            switch self {
            case .notScanned: tr("The project has not been scanned yet.")
            case .noRunner: tr("No PHP test framework is installed in this project.")
            case .noProfile: tr("There is no execution profile. Create one in Environments.")
            }
        }
    }

    /// Starts (or queues) a run with the default profile. Returns without running when the
    /// database guard needs a confirmation: `pendingConfirmation` is set instead.
    func run(_ scope: RunScope, coverage: Bool = false, confirmed: Bool = false, profile chosen: ExecutionProfile? = nil) async throws {
        try await start(.scope(scope), coverage: coverage, confirmed: confirmed, profile: chosen)
    }

    func run(configuration: RunConfiguration, confirmed: Bool = false) async throws {
        try await start(.configuration(configuration), coverage: configuration.collectCoverage, confirmed: confirmed, profile: nil)
    }

    /// Runs what was waiting for the database confirmation.
    func confirm(_ pending: PendingRun) async throws {
        pendingConfirmation = nil
        try await start(pending.target, coverage: pending.coverage, confirmed: true, profile: pending.profile)
    }

    /// `title` replaces the scope's title (Watch Mode: "Invoice.php → 3 tests").
    func start(_ target: RunTarget, coverage: Bool, confirmed: Bool, profile chosen: ExecutionProfile?,
               title customTitle: String? = nil, fromWatch: Bool = false) async throws {
        guard let report else { throw RunError.notScanned }
        guard let runner = FrameworkRegistry.phpRunner(for: report), let binary = runner.kind.binary else { throw RunError.noRunner }

        // Steps, title and profile of the run.
        let plan: [RunConfiguration.Step]
        let title: String
        var profile = chosen
        var configuration: RunConfiguration?
        var stopOnFailure = false
        switch target {
        case .scope(let scope):
            plan = [RunConfiguration.Step(scope: scope)]
            title = customTitle ?? scope.title
        case .configuration(let c):
            plan = c.steps
            title = c.name
            configuration = c
            stopOnFailure = c.stopOnFailure
            if profile == nil { profile = profiles.first { $0.id == c.profileId } }
        }
        guard !plan.isEmpty else { return }
        guard let profile = profile ?? defaultProfile else { throw RunError.noProfile }

        // Files of the tests about to run: destructive traits only count where they apply.
        let allTests = catalog?.suites.flatMap(\.tests) ?? []
        let scopeFiles: Set<String>? = plan.contains { $0.scope == .all } ? nil : {
            let ids = Set(plan.flatMap { $0.scope.testIDs(in: catalog) })
            return Set(allTests.filter { ids.contains($0.id) }.map(\.file))
        }()
        let verdict = DatabaseGuard.evaluate(report: report, profile: profile, root: root,
                                             usage: databaseUsage, scopeFiles: scopeFiles)
        if verdict.level == .danger, !confirmed, !isConfirmed(verdict) {
            pendingConfirmation = PendingRun(target: target, coverage: coverage, verdict: verdict, profile: profile)
            return
        }
        if confirmed { rememberConfirmation(verdict) }

        // Coverage: Xdebug only collects it in "coverage" mode (PCOV ignores the variable).
        var runProfile = profile
        if coverage, runProfile.environment["XDEBUG_MODE"] == nil { runProfile.environment["XDEBUG_MODE"] = "coverage" }
        let builder = await commandBuilder(for: runProfile)
        let id = UUID()
        var steps: [RunJob.Step] = []
        var commands: [String] = []
        for (index, step) in plan.enumerated() {
            let tracked = try builder.trackedTool(
                binary, PHPRunArguments.arguments(for: step.scope, runner: runner.kind) + step.extraArguments + PHPRunArguments.reporting
                    + (coverage ? PHPRunArguments.coverage : []),
                owner: "project\(projectID)", runID: "\(id.uuidString)-\(index)")
            if index == 0, let cleanup = tracked.cleanupOrphans {
                // Runs of one project never overlap, so any test process of this project still alive
                // in the container is an orphan (e.g. from a TestDeck version that could not stop it).
                steps.append(RunJob.Step(role: .pre, spec: cleanup, isHousekeeping: true))
            }
            if index == 0 { steps += try profile.preCommands.map { RunJob.Step(role: .pre, spec: try builder.shell($0)) } }
            let label = plan.count > 1 ? tr("Step {1}/{2} · {3}", "\(index + 1)", "\(plan.count)", "\(step.title)") : nil
            steps.append(RunJob.Step(role: .main, spec: tracked.run, stop: tracked.stop, label: label))
            commands.append(tracked.run.commandLine)
        }
        steps += try profile.postCommands.map { RunJob.Step(role: .post, spec: try builder.shell($0)) }

        let directory = paths.runDirectory(id)
        let matcher = ResultMatcher(catalog: catalog, projectPath: builder.projectPath,
                                    paths: PathMapper(processRoot: builder.projectPath, localRoot: root.path, links: vendorLinks))
        var seen = Set<String>()
        let planned = plan.flatMap { $0.scope.testIDs(in: catalog) }.filter { seen.insert($0).inserted }
        let scope = plan.count == 1 ? plan[0].scope : .tests([])
        let run = TestRunState(id: id, scope: scope, title: title, profileName: profile.name,
                               commandLine: commands.joined(separator: "\n"), outputDirectory: directory,
                               matcher: matcher, plannedCount: planned.count, configuration: configuration,
                               collectsCoverage: coverage, coversAllTests: plan.contains(where: \.runsEveryTest))
        run.onResults = { [weak self, weak run] results, over in
            self?.board.merge(results, runIsOver: over)
            if over, let run {
                self?.saveToHistory(run, profile: profile)
                self?.runEnded(run, fromWatch: fromWatch)
            }
        }
        runs.append(run)
        board.markQueued(planned)
        if runs.count > 20 { runs.removeFirst(runs.count - 20) }
        if verdict.level != .safe {
            for reason in verdict.reasons { run.appendInfo("⚠︎ \(reason)") }
        }
        try? (steps.map { "[\($0.role.rawValue)] \($0.spec.commandLine)" }.joined(separator: "\n") + "\n")
            .write(to: directory.appendingPathComponent("command.txt"), atomically: true, encoding: .utf8)

        let root = root
        Task { run.git = await GitService.resolved(using: self.runtime).snapshot(at: root.path) }
        await engine.submit(RunJob(id: id, resourceKey: "project-\(projectID)", steps: steps, stopOnFailure: stopOnFailure),
                            handler: run.collector.handler)
    }

    // MARK: Configurations

    func saveConfiguration(_ c: RunConfiguration) throws {
        try configurationStore?.save(c)
    }

    func duplicateConfiguration(_ c: RunConfiguration) throws {
        try configurationStore?.duplicate(c)
    }

    func deleteConfiguration(_ c: RunConfiguration) throws {
        if let id = c.id { try configurationStore?.delete(id) }
    }

    func exportConfiguration(_ c: RunConfiguration) throws -> Data {
        try RunConfigurationStore.export(c, profiles: profiles)
    }

    func importConfiguration(_ data: Data) throws {
        try configurationStore?.importConfiguration(data, projectId: projectID, profiles: profiles)
    }

    private func saveToHistory(_ run: TestRunState, profile: ExecutionProfile) {
        guard let historyStore else { return }
        let (status, detail, exitCode) = RunRecord.status(from: run.status)
        let ms = run.duration.map { Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15 }
        let outcomes = run.results.outcomes
        var record = RunRecord(id: run.id.uuidString, projectId: projectID, profileId: profile.id, profileName: profile.name,
                               scope: run.scope, status: status, statusDetail: detail, exitCode: exitCode,
                               startedAt: run.startedAt, finishedAt: run.finishedAt, durationMs: ms, command: run.commandLine,
                               gitBranch: run.git?.branch, gitSha: run.git?.sha, gitDirty: run.git?.isDirty,
                               outcomes: outcomes, outputDirectory: run.outputDirectory.path,
                               configurationId: run.configuration?.id, configurationName: run.configuration?.name,
                               scopeTitle: run.title, coversAllTests: run.coversAllTests)
        if record.isFullRun, record.status != .cancelled, record.status != .couldNotRun {
            record.gate = qualityGate(lastFullRun: record, coverage: run.collectsCoverage ? run.coverage?.lineRate : nil)
        }
        let keep = UserDefaults.standard.object(forKey: Self.keepRunsKey) as? Int ?? 200
        defer { savedRunIDs.insert(run.id) }
        do {
            let removed = try historyStore.save(record, outcomes: outcomes, keepRuns: keep)
            Self.removeOutputFolders(removed, under: paths.runs)
        } catch {
            run.appendInfo(tr("Could not save this run to the history: {1}", "\(error.localizedDescription)"))
            return
        }
        guard run.collectsCoverage else { return }
        if let report = run.coverage {
            let driver = profile.id.flatMap { validations[$0]?.coverageDrivers.first }
            do {
                try coverageStore?.save(report, runId: run.id.uuidString, projectId: projectID, driver: driver)
            } catch {
                run.appendInfo(tr("Could not save the coverage report: {1}", "\(error.localizedDescription)"))
            }
        } else if case .cancelled = run.status {
        } else {
            let hasSource = !(report?.phpunit?.sourceIncludes.isEmpty ?? true)
            let reason = hasSource
                ? tr("No coverage report: the PHP of “{1}” has no coverage driver. Install PCOV or Xdebug (Environments › Validate shows which one is loaded).", "\(profile.name)")
                : tr("No coverage report: phpunit.xml has no <source><include> section listing the code to measure (e.g. <directory>app</directory>).")
            run.coverageProblem = reason
            run.appendInfo(reason)
        }
    }

    // MARK: Setup wizard

    enum SetupError: LocalizedError {
        case noProfile, composerNotFound, toolNotFound(String)
        var errorDescription: String? {
            switch self {
            case .toolNotFound(let tool): tr("{1} was not found on this Mac. Install Node.js (and {2}) or set its path in Settings.", "\(tool)", "\(tool)")
            case .noProfile: tr("There is no execution profile to run the command with. Create one in Environments.")
            case .composerNotFound: tr("Composer was not found. Install it (brew install composer) or set its path in Settings.")
            }
        }
    }

    /// Process for a wizard command, run in the default profile's environment.
    func setupCommandSpec(_ arguments: [String]) async throws -> ProcessSpec {
        // JavaScript tools run on this Mac, like Cypress itself (never in the PHP container).
        if let tool = arguments.first, NodeInfo.PackageManager(rawValue: tool) != nil {
            guard let executable = await runtime.resolve(tool) else { throw SetupError.toolNotFound(tool) }
            return ProcessSpec(executable: executable, arguments: Array(arguments.dropFirst()),
                               environment: await runtime.loginShellEnvironment(), workingDirectory: root.path,
                               timeout: .seconds(1800))
        }
        guard let profile = defaultProfile else { throw SetupError.noProfile }
        let builder = await commandBuilder(for: profile)
        if let first = arguments.first, first.hasPrefix("vendor/bin/") {
            return try builder.tool(first, Array(arguments.dropFirst()), timeout: .seconds(300))
        }
        var local: String?
        if arguments.first == "composer", !profile.kind.usesDocker {
            guard let composer = await runtime.resolve("composer") else { throw SetupError.composerNotFound }
            local = composer
        }
        return try builder.projectCommand(arguments, localExecutable: local)
    }

    var backupDirectory: URL {
        paths.backups.appendingPathComponent("project\(projectID)", isDirectory: true)
            .appendingPathComponent(ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-"), isDirectory: true)
    }

    // MARK: Coverage

    func coverageReport(_ summary: CoverageSummary) -> CoverageReport? {
        guard var report = try? coverageStore?.report(for: summary) else { return nil }
        // Reports stored before packages in vendor/ were mapped keep absolute paths: map them now.
        let mapper = PathMapper(processRoot: defaultProfile?.containerPath ?? processRoot, localRoot: root.path, links: vendorLinks)
        report.files = report.files.map { f in
            var f = f
            if f.path.hasPrefix("/"), let rel = mapper.relative(f.path) { f.path = rel }
            return f
        }
        return report
    }

    /// Deletes raw output folders, only inside TestDeck's own Runs folder.
    static func removeOutputFolders(_ folders: [String], under runs: URL) {
        let base = runs.standardizedFileURL.path + "/"
        for folder in folders where URL(fileURLWithPath: folder).standardizedFileURL.path.hasPrefix(base) {
            try? FileManager.default.removeItem(atPath: folder)
        }
    }

    func stop() async {
        for run in runs where run.isActive { await engine.cancel(run.id) }
    }

    private var confirmationKey: String { "databaseGuardConfirmed.\(projectID)" }

    private func isConfirmed(_ verdict: DatabaseGuard.Verdict) -> Bool {
        (UserDefaults.standard.stringArray(forKey: confirmationKey) ?? []).contains(verdict.fingerprint)
    }

    /// The confirmation is tied to this exact configuration: if the database settings change,
    /// TestDeck asks again.
    private func rememberConfirmation(_ verdict: DatabaseGuard.Verdict) {
        var list = UserDefaults.standard.stringArray(forKey: confirmationKey) ?? []
        if !list.contains(verdict.fingerprint) { list.append(verdict.fingerprint) }
        UserDefaults.standard.set(list, forKey: confirmationKey)
    }

    func phpInstallations() async -> [PHPInstallation] {
        let path = await runtime.loginShellEnvironment()["PATH"]
        return await Task.detached { PHPLocator.installations(loginPATH: path) }.value
    }
}
