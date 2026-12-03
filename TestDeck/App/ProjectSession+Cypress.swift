import DeckGit
import DeckProcess
import Foundation
import TestDeckKit

/// Whether the application under test answers at Cypress's baseUrl.
enum BaseURLState: Equatable {
    case unknown
    case checking
    /// Any HTTP answer (a redirect to the login page is fine).
    case reachable(status: Int, at: Date)
    case unreachable(String, at: Date)
}

/// A Cypress run: progress and results read live from TestDeck's reporter, final results
/// from the files it writes per spec.
@Observable
final class CypressRunState: Identifiable {
    enum Phase: Equatable {
        case queued
        case running
        case finished(E2ERun.Status)
    }

    let id: UUID
    let title: String
    let specs: [String]?
    let startedAt = Date()
    let commandLine: String
    let reportDirectory: URL
    var phase: Phase = .queued
    /// Ids of the selected tests when the run filters its specs (nil = whole specs).
    var only: Set<String>?
    var progress: CypressProgress?
    var detail: String?
    var duration: Duration?
    /// Tests reported by this run so far.
    var reported: Set<String> = []
    /// Console output, capped to the last ~400 KB.
    private(set) var output = ""
    /// Start of a line not yet complete.
    private var partialLine = ""

    init(id: UUID, title: String, specs: [String]?, commandLine: String, reportDirectory: URL) {
        self.id = id
        self.title = title
        self.specs = specs
        self.commandLine = commandLine
        self.reportDirectory = reportDirectory
    }

    var isActive: Bool {
        if case .finished = phase { return false }
        return true
    }

    func append(_ text: String) {
        output += text
        if output.utf8.count > 500_000 { output = String(output.suffix(400_000)) }
    }

    /// Adds a chunk of output and returns the reporter's events it completes. Event lines
    /// show in the console as a readable line per test.
    func consume(_ chunk: String) -> [CypressReporter.Event] {
        let text = partialLine + chunk
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        partialLine = String(lines.removeLast())
        var events: [CypressReporter.Event] = []
        var shown = ""
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(CypressReporter.prefix.trimmingCharacters(in: .whitespaces)) {
                guard let event = CypressReporter.event(line: line) else { continue }
                events.append(event)
                if let readable = CypressReporter.consoleLine(event) { shown += readable + "\n" }
            } else {
                shown += line + "\n"
            }
        }
        if !shown.isEmpty { append(shown) }
        return events
    }

    /// Output still waiting for its newline when the process ended.
    func flush() {
        if !partialLine.isEmpty, !partialLine.hasPrefix(CypressReporter.prefix) { append(partialLine) }
        partialLine = ""
    }
}

enum CypressError: LocalizedError {
    case notInstalled
    var errorDescription: String? {
        switch self {
        case .notInstalled: tr("Cypress is not installed in node_modules: run npm install first.")
        }
    }
}

extension ProjectSession {
    /// Spec file Cypress is running now (Cypress prints it relative to the spec folder).
    var runningCypressSpec: String? {
        guard let run = cypressRun, case .running = run.phase, let p = run.progress else { return nil }
        return cypress?.specs.first { $0.file == p.spec || $0.file.hasSuffix("/" + p.spec) }?.file
    }

    /// Latest status of a Cypress test; queued / running while a run covers its spec.
    func cypressStatus(_ test: DiscoveredTest) -> TestStatus {
        if let run = cypressRun, run.isActive, run.specs?.contains(test.file) ?? true, run.only?.contains(test.id) ?? true,
           !run.reported.contains(test.id) {
            return runningCypressSpec == test.file ? .running : .queued
        }
        return cypressResults[test.id]?.testStatus ?? .notRun
    }

    /// Spec files with a failed test in their latest result.
    var failedCypressSpecs: [String] {
        Array(Set(cypressResults.values.filter { $0.status == .failed }.map(\.file))).sorted()
    }

    /// The Cypress run is the latest of the two kinds (for the run bar and the console).
    var cypressRunIsLatest: Bool {
        guard let c = cypressRun else { return false }
        guard let php = currentRun else { return true }
        return c.isActive || (!php.isActive && c.startedAt > php.startedAt)
    }

    var hasCypressBinary: Bool {
        FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(CypressCommand.binary).path)
    }

    /// Specs of a run (nil = all) that reset the database.
    func resettingSpecs(_ specs: [String]?) -> [String] {
        guard let cypress else { return [] }
        let resets = Set(cypress.databaseResetFiles)
        // The support file runs with every spec.
        if let support = cypress.config.supportFile, resets.contains(Self.relativePath(support)) {
            return specs ?? cypress.specs.map(\.file)
        }
        return (specs ?? cypress.specs.map(\.file)).filter(resets.contains)
    }

    /// Why a run needs an explicit confirmation, nil when it is safe.
    func cypressRunRisk(_ specs: [String]?) -> CypressEnvironmentCheck.State? {
        guard let check = cypressEnvironment, !check.isSafe, !resettingSpecs(specs).isEmpty else { return nil }
        return check.state
    }

    /// Runs `specs` (nil = all) headless on this Mac, in the project's queue.
    /// `only`: run just these tests of the specs (TestDeck's support file skips the others).
    func runCypress(specs: [String]?, title: String, only: [DiscoveredTest]? = nil) async throws {
        guard cypress != nil else { return }
        guard hasCypressBinary else { throw CypressError.notInstalled }
        guard cypressRun?.isActive != true else { return }
        let id = UUID()
        let reportDirectory = paths.runDirectory(id).appendingPathComponent("cypress-results", isDirectory: true)
        try FileManager.default.createDirectory(at: reportDirectory, withIntermediateDirectories: true)
        let reporter = try CypressReporter.install(in: paths.runDirectory(id))
        var environment = await runtime.loginShellEnvironment()
        environment.merge(CypressCommand.environment) { _, new in new }
        var supportFile: String?
        if let only, let cypress {
            supportFile = try CypressOnly.install(in: paths.runDirectory(id),
                                                  projectSupport: CypressOnly.projectSupportFile(root: root, config: cypress.config)).path
            environment.merge(CypressOnly.environment(only)) { _, new in new }
        }
        let spec = ProcessSpec(executable: root.appendingPathComponent(CypressCommand.binary).path,
                               arguments: CypressCommand.arguments(specs: specs, reporter: reporter.path, reportDirectory: reportDirectory.path,
                                                                   supportFile: supportFile),
                               environment: environment, workingDirectory: root.path, timeout: .seconds(7200),
                               terminationGrace: .seconds(5))
        let state = CypressRunState(id: id, title: title, specs: specs, commandLine: spec.commandLine, reportDirectory: reportDirectory)
        state.only = only.map { Set($0.map(\.id)) }
        cypressRun = state
        let job = RunJob(id: id, resourceKey: "project-\(projectID)", steps: [RunJob.Step(role: .main, spec: spec)])
        await engine.submit(job) { [weak self] event in
            switch event {
            case .stepStarted:
                Task { @MainActor in state.phase = .running }
            case .stdout(let data), .stderr(let data):
                let text = String(decoding: data, as: UTF8.self)
                let progress = text.split(separator: "\n").compactMap { CypressProgress.parse(line: String($0)) }.last
                Task { @MainActor in
                    let events = state.consume(text)
                    if let progress { state.progress = progress }
                    self?.applyCypressEvents(events, to: state)
                }
            case .finished(let outcome, let duration):
                Task { @MainActor in self?.finishCypress(state, outcome: outcome, duration: duration) }
            default: break
            }
        }
    }

    func stopCypress() async {
        guard let run = cypressRun, run.isActive else { return }
        await engine.cancel(run.id)
    }

    /// Results of the tests that just ended; a spec's end reads its results file (tests that
    /// did not run because a hook failed are only there).
    private func applyCypressEvents(_ events: [CypressReporter.Event], to state: CypressRunState) {
        guard let cypress, !events.isEmpty else { return }
        let results = events.compactMap(CypressReporter.result(of:))
        // Tests the run skipped because they were not selected keep their last result.
        for o in CypressResults.outcomes(results, catalog: cypress) where state.only?.contains(o.id) ?? true {
            cypressResults[o.id] = o
            state.reported.insert(o.id)
        }
        if events.contains(where: { $0.event == .specEnd }) { collectCypressResults(state) }
    }

    /// Reads the results files written so far into `cypressResults`.
    @discardableResult
    private func collectCypressResults(_ state: CypressRunState, screenshots: [String] = []) -> [CypressOutcome] {
        guard let cypress else { return [] }
        let outcomes = CypressResults.outcomes(CypressReporter.load(directory: state.reportDirectory), catalog: cypress,
                                               screenshots: screenshots)
            .filter { state.only?.contains($0.id) ?? true }
        for o in outcomes { cypressResults[o.id] = o }
        state.reported.formUnion(outcomes.map(\.id))
        return outcomes
    }

    private func finishCypress(_ state: CypressRunState, outcome: RunOutcome, duration: Duration) {
        state.duration = duration
        state.flush()
        // Cypress keeps screenshots only until the next run: copy the failure ones.
        let shotsFolder = cypress?.config.screenshotsFolder ?? "cypress/screenshots"
        let all = CypressResults.screenshots(root: root, folder: shotsFolder)
        var outcomes = collectCypressResults(state, screenshots: all)
        let copies = paths.runDirectory(state.id).appendingPathComponent("screenshots", isDirectory: true)
        for i in outcomes.indices where !outcomes[i].screenshots.isEmpty {
            outcomes[i].screenshots = outcomes[i].screenshots.compactMap { relative in
                let source = root.appendingPathComponent(relative)
                let target = copies.appendingPathComponent(relative.replacingOccurrences(of: "/", with: "_"))
                try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                return (try? FileManager.default.copyItem(at: source, to: target)) != nil ? target.path : nil
            }
            cypressResults[outcomes[i].id] = outcomes[i]
        }

        var status: E2ERun.Status
        switch outcome {
        case .completed(let code):
            status = code == 0 ? .passed : .failed
            if code != 0, outcomes.isEmpty {
                status = .couldNotRun
                state.detail = Self.cypressProblem(in: state.output) ?? tr("Cypress exited with code {1} before running any test.", "\(code)")
            }
        case .cancelled: status = .cancelled
        case .timedOut:
            status = .failed
            state.detail = tr("Stopped after the 2 hour limit.")
        case .failedToRun(let message):
            status = .couldNotRun
            state.detail = message
        }
        state.phase = .finished(status)

        // Stopped before Cypress's after() hook: put the development .env back.
        if let restored = try? CypressEnvironmentCheck.restoreIfSwapped(root: root), restored {
            state.detail = [state.detail, tr("The development .env was restored (the run ended before Cypress could do it).")]
                .compactMap { $0 }.joined(separator: " ")
        }
        if let cypress { cypressEnvironment = CypressEnvironmentCheck.inspect(root: root, catalog: cypress) }

        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let projectId = projectID, root = root, store = e2eStore, runtime = runtime
        let run = (title: state.title, specs: state.specs, startedAt: state.startedAt, detail: state.detail,
                   command: state.commandLine, id: state.id.uuidString)
        Task {
            let git = await GitService.resolved(using: runtime).snapshot(at: root.path)
            try? store?.save(E2ERun(id: run.id, projectId: projectId, scopeTitle: run.title, specs: run.specs,
                                    startedAt: run.startedAt, durationMs: ms, status: status, detail: run.detail,
                                    gitBranch: git?.branch, gitSha: git?.sha, command: run.command, outcomes: outcomes))
        }
        RunNotifier.cypressEnded(state, status: status, outcomes: outcomes, project: projectName)
    }

    /// A line of Cypress's output explaining why nothing ran (server not reachable, no specs…).
    static func cypressProblem(in output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let markers = ["Cypress could not verify", "Can't run because no spec files were found", "Cypress failed to",
                       "Your configFile is invalid", "Error:", "We could not find"]
        return lines.first { line in markers.contains { line.hasPrefix($0) } }
    }

    static func relativePath(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        return p
    }

    /// `cypress open` (the interactive Cypress app) on this Mac. Not queued: it is a window the
    /// user drives; the specs it runs still switch to .env.cypress through the support file.
    func openCypress() async throws {
        guard hasCypressBinary else { throw CypressError.notInstalled }
        var environment = await runtime.loginShellEnvironment()
        environment.removeValue(forKey: "NO_COLOR")
        let process = Process()
        process.executableURL = root.appendingPathComponent(CypressCommand.binary)
        process.arguments = ["open", "--e2e"]
        process.currentDirectoryURL = root
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Manual restore, when a run outside TestDeck left `.env` swapped.
    func restoreDevelopmentEnv() throws {
        try CypressEnvironmentCheck.restoreIfSwapped(root: root)
        if let cypress { cypressEnvironment = CypressEnvironmentCheck.inspect(root: root, catalog: cypress) }
    }

    /// One request to the baseUrl (3 s): Cypress needs the app running (e.g. `sail up`).
    func checkBaseURL() async {
        guard let string = cypress?.config.baseUrl, let url = URL(string: string) else {
            baseURLState = .unknown
            return
        }
        baseURLState = .checking
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "HEAD"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            baseURLState = .reachable(status: (response as? HTTPURLResponse)?.statusCode ?? 0, at: Date())
        } catch {
            baseURLState = .unreachable(error.localizedDescription, at: Date())
        }
    }
}

/// Reports a redirect as the answer instead of following it (the login page is enough).
/// Completion-handler form: the async variant crashes the Swift 6 compiler (SILGen thunk).
nonisolated private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum NodeInstallState: Equatable {
    case idle, running
    case failed(String)
}

extension ProjectSession {
    /// Installs the project's JavaScript dependencies (Cypress is declared but missing), then
    /// scans again. Output is kept only for the error message.
    func installNodeDependencies() async {
        guard nodeInstall != .running else { return }
        nodeInstall = .running
        let manager = report?.node?.packageManager ?? .npm
        do {
            let spec = try await setupCommandSpec(CypressScaffold.installDependenciesCommand(manager))
            let handle = try ProcessRunner.start(spec)
            var tail: [String] = []
            var out = LineSplitter(), err = LineSplitter()
            var succeeded = false
            for await event in handle.events {
                switch event {
                case .stdout(let d): tail += out.append(d).map(ANSI.strip)
                case .stderr(let d): tail += err.append(d).map(ANSI.strip)
                case .exited(let r): succeeded = r.succeeded
                case .started: break
                }
                if tail.count > 40 { tail.removeFirst(tail.count - 40) }
            }
            if succeeded {
                nodeInstall = .idle
                await refresh()
            } else {
                let last = tail.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(3).joined(separator: "\n")
                nodeInstall = .failed(tr("{1} failed", "\(spec.commandLine)") + (last.isEmpty ? "." : ":\n\(last)"))
            }
        } catch {
            nodeInstall = .failed(error.localizedDescription)
        }
    }
}
