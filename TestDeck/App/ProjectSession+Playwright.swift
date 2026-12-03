import DeckGit
import DeckProcess
import Foundation
import Observation
import TestDeckKit

/// A Playwright run: progress and results read live from TestDeck's reporter, the final
/// results from the file it writes at the end.
@MainActor
@Observable
final class PlaywrightRunState: Identifiable {
    enum Phase: Equatable {
        case queued
        case running
        case finished(E2ERun.Status)
    }

    let id: UUID
    let title: String
    /// nil = every test file.
    let files: [String]?
    let startedAt = Date()
    let commandLine: String
    let resultsFile: URL
    var phase: Phase = .queued
    /// Tests Playwright will run (its count: one per browser project).
    var total: Int?
    var finished = 0
    var failed = 0
    /// The test running now ("file › describe › title").
    var current: String?
    var detail: String?
    var duration: Duration?
    /// Tests reported by this run so far.
    var reported: Set<String> = []
    /// Ids of the selected tests when only some tests of the files run (nil = whole files).
    var only: Set<String>?
    var events: [PlaywrightReporter.Event] = []
    var outcomes: [CypressOutcome] = []
    private(set) var output = ""
    private var partialLine = ""

    init(id: UUID, title: String, files: [String]?, commandLine: String, resultsFile: URL) {
        self.id = id
        self.title = title
        self.files = files
        self.commandLine = commandLine
        self.resultsFile = resultsFile
    }

    var isActive: Bool {
        if case .finished = phase { return false }
        return true
    }

    func covers(_ file: String) -> Bool { files?.contains(file) ?? true }

    /// Adds output; returns the reporter events it completes. Event lines show in the console
    /// as one readable line per test.
    func consume(_ chunk: String) -> [PlaywrightReporter.Event] {
        let text = partialLine + chunk
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        partialLine = String(lines.removeLast())
        var events: [PlaywrightReporter.Event] = []
        var shown = ""
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(PlaywrightReporter.prefix.trimmingCharacters(in: .whitespaces)) {
                guard let event = PlaywrightReporter.event(line: line) else { continue }
                events.append(event)
                if let readable = PlaywrightReporter.consoleLine(event) { shown += readable + "\n" }
            } else {
                shown += ANSI.strip(String(line)) + "\n"
            }
        }
        if !shown.isEmpty {
            output += shown
            if output.utf8.count > 500_000 { output = String(output.suffix(400_000)) }
        }
        return events
    }

    func flush() {
        if !partialLine.isEmpty, !partialLine.hasPrefix(PlaywrightReporter.prefix) { output += partialLine }
        partialLine = ""
    }
}

enum PlaywrightError: LocalizedError {
    case notInstalled
    var errorDescription: String? {
        switch self {
        case .notInstalled: tr("Playwright is not installed in node_modules: run npm install first.")
        }
    }
}

/// Playwright: always on this Mac, from node_modules, in the project's queue. Traces of failed
/// tests are kept (`--trace=retain-on-failure`) and copied with the screenshots into the run's
/// folder, because Playwright empties test-results/ at the next run.
extension ProjectSession {
    var hasPlaywrightBinary: Bool {
        FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(PlaywrightCommand.binary).path)
    }

    func playwrightStatus(_ test: DiscoveredTest) -> TestStatus {
        if let run = playwrightRun, run.isActive, run.covers(test.file), run.only?.contains(test.id) ?? true,
           !run.reported.contains(test.id) {
            let path = test.file + " › " + (test.describePath + [test.name]).joined(separator: " › ")
            return run.phase == .running && run.current == path ? .running : .queued
        }
        return playwrightResults[test.id]?.testStatus ?? .notRun
    }

    var failedPlaywrightFiles: [String] {
        Array(Set(playwrightResults.values.filter { $0.status == .failed }.map(\.file))).sorted()
    }

    /// The Playwright run is newer than every other run (run bar, console).
    var playwrightRunIsLatest: Bool {
        guard let pw = playwrightRun else { return false }
        if pw.isActive { return true }
        if let php = currentRun, php.isActive || php.startedAt > pw.startedAt { return false }
        if let c = cypressRun, c.isActive || c.startedAt > pw.startedAt { return false }
        if let js = jsUnitRun, js.isActive || js.startedAt > pw.startedAt { return false }
        return true
    }

    /// `only`: run just these tests (Playwright's `file:line`).
    func runPlaywright(files: [String]?, title: String, only: [DiscoveredTest]? = nil) async throws {
        guard playwright != nil else { return }
        guard hasPlaywrightBinary else { throw PlaywrightError.notInstalled }
        guard playwrightRun?.isActive != true else { return }
        let id = UUID()
        let directory = paths.runDirectory(id)
        let reporter = try PlaywrightReporter.install(in: directory)
        let resultsFile = directory.appendingPathComponent("playwright-results.json")
        var environment = await runtime.loginShellEnvironment()
        environment.merge(PlaywrightCommand.environment(resultsFile: resultsFile.path)) { _, new in new }
        let spec = ProcessSpec(executable: root.appendingPathComponent(PlaywrightCommand.binary).path,
                               arguments: PlaywrightCommand.arguments(files: only.map(PlaywrightCommand.locations) ?? files,
                                                                      reporter: reporter.path),
                               environment: environment, workingDirectory: root.path, timeout: .seconds(7200),
                               terminationGrace: .seconds(5))
        let state = PlaywrightRunState(id: id, title: title, files: files, commandLine: spec.commandLine, resultsFile: resultsFile)
        state.only = only.map { Set($0.map(\.id)) }
        playwrightRun = state
        let job = RunJob(id: id, resourceKey: "project-\(projectID)", steps: [RunJob.Step(role: .main, spec: spec)])
        await engine.submit(job) { [weak self] event in
            switch event {
            case .stepStarted:
                Task { @MainActor in state.phase = .running }
            case .stdout(let data), .stderr(let data):
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in
                    let events = state.consume(text)
                    self?.applyPlaywrightEvents(events, to: state)
                }
            case .finished(let outcome, let duration):
                Task { @MainActor in self?.finishPlaywright(state, outcome: outcome, duration: duration) }
            default: break
            }
        }
    }

    func stopPlaywright() async {
        guard let run = playwrightRun, run.isActive else { return }
        await engine.cancel(run.id)
    }

    private func applyPlaywrightEvents(_ events: [PlaywrightReporter.Event], to state: PlaywrightRunState) {
        guard let playwright, !events.isEmpty else { return }
        for e in events {
            switch e.event {
            case .begin: state.total = e.total
            case .testBegin: state.current = (e.file ?? "") + " › " + (e.titles ?? []).joined(separator: " › ")
            case .test:
                state.finished += 1
                if PlaywrightReporter.isFailure(e) { state.failed += 1 }
            case .error: state.detail = e.message
            case .end: break
            }
        }
        state.events += events.filter { $0.event == .test }
        // Live results: every test that ended so far (retries keep the last attempt).
        for o in PlaywrightReporter.outcomes(state.events, specs: playwright.specs) {
            playwrightResults[o.id] = o
            state.reported.insert(o.id)
        }
    }

    private func finishPlaywright(_ state: PlaywrightRunState, outcome: RunOutcome, duration: Duration) {
        state.duration = duration
        state.flush()
        state.current = nil
        let specs = playwright?.specs ?? []
        let stored = PlaywrightReporter.load(state.resultsFile)
        var outcomes = PlaywrightReporter.outcomes(stored.isEmpty ? state.events : stored, specs: specs)

        // Playwright empties test-results/ at the next run: copy traces and screenshots.
        let copies = paths.runDirectory(state.id).appendingPathComponent("attachments", isDirectory: true)
        func keep(_ path: String) -> String? {
            let source = URL(fileURLWithPath: path.hasPrefix("/") ? path : root.appendingPathComponent(path).path)
            let name = source.deletingLastPathComponent().lastPathComponent + "-" + source.lastPathComponent
            let target = copies.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            return (try? FileManager.default.copyItem(at: source, to: target)) != nil ? target.path : nil
        }
        for i in outcomes.indices {
            outcomes[i].screenshots = outcomes[i].screenshots.compactMap(keep)
            outcomes[i].trace = outcomes[i].trace.flatMap(keep)
        }
        state.outcomes = outcomes
        for o in outcomes {
            playwrightResults[o.id] = o
            state.reported.insert(o.id)
        }

        var status: E2ERun.Status
        switch outcome {
        case .completed(let code):
            status = outcomes.contains { $0.status == .failed } ? .failed : (code == 0 ? .passed : .failed)
            if outcomes.isEmpty, code != 0 {
                status = .couldNotRun
                state.detail = state.detail ?? Self.playwrightProblem(in: state.output) ?? tr("Playwright exited with code {1} before running any test.", "\(code)")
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

        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let projectId = projectID, projectRoot = root, store = e2eStore, runtime = runtime
        let run = (title: state.title, files: state.files, startedAt: state.startedAt, detail: state.detail,
                   command: state.commandLine, id: state.id.uuidString)
        Task {
            let git = await GitService.resolved(using: runtime).snapshot(at: projectRoot.path)
            try? store?.save(E2ERun(id: run.id, projectId: projectId, framework: "playwright", scopeTitle: run.title,
                                    specs: run.files, startedAt: run.startedAt, durationMs: ms, status: status, detail: run.detail,
                                    gitBranch: git?.branch, gitSha: git?.sha, command: run.command, outcomes: outcomes))
        }
        RunNotifier.playwrightEnded(state, status: status, project: projectName)
    }

    /// The line of Playwright's output explaining why nothing ran.
    static func playwrightProblem(in output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let markers = ["Error: No tests found", "No tests found", "browserType.launch", "Executable doesn't exist",
                       "Error:", "SyntaxError"]
        return lines.first { line in markers.contains { line.hasPrefix($0) } }
    }

    /// `playwright show-trace` (the trace viewer, a window of its own).
    func openPlaywrightTrace(_ path: String) async throws {
        try await launchPlaywright(["show-trace", path])
    }

    /// `playwright test --ui` (UI mode) on this Mac: the user drives it.
    func openPlaywrightUI() async throws {
        try await launchPlaywright(["test", "--ui"])
    }

    private func launchPlaywright(_ arguments: [String]) async throws {
        guard hasPlaywrightBinary else { throw PlaywrightError.notInstalled }
        var environment = await runtime.loginShellEnvironment()
        environment.removeValue(forKey: "NO_COLOR")
        environment.removeValue(forKey: "CI")
        let process = Process()
        process.executableURL = root.appendingPathComponent(PlaywrightCommand.binary)
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
