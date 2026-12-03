import DeckGit
import DeckProcess
import Foundation
import Observation
import TestDeckKit

/// A Vitest / Jest run: files done read live from the runner's output, results from its JSON
/// report when it ends.
@MainActor
@Observable
final class JSUnitRunState: Identifiable {
    enum Phase: Equatable {
        case queued
        case running
        case finished(E2ERun.Status)
    }

    let id: UUID
    let framework: JSUnitFramework
    let title: String
    /// nil = every test file.
    let files: [String]?
    let fileCount: Int
    let startedAt = Date()
    let commandLine: String
    let resultsFile: URL
    let coverageDirectory: URL?
    var phase: Phase = .queued
    /// Test files the runner reported as ended.
    var finishedFiles: Set<String> = []
    var detail: String?
    var duration: Duration?
    var outcomes: [CypressOutcome] = []
    /// Line coverage of this run (0…1), when collected.
    var lineCoverage: Double?
    private(set) var output = ""
    private var partialLine = ""

    init(id: UUID, framework: JSUnitFramework, title: String, files: [String]?, fileCount: Int, commandLine: String,
         resultsFile: URL, coverageDirectory: URL?) {
        self.id = id
        self.framework = framework
        self.title = title
        self.files = files
        self.fileCount = fileCount
        self.commandLine = commandLine
        self.resultsFile = resultsFile
        self.coverageDirectory = coverageDirectory
    }

    var isActive: Bool {
        if case .finished = phase { return false }
        return true
    }

    func covers(_ file: String) -> Bool { files?.contains(file) ?? true }

    /// Adds output; returns nothing, but records the files that ended.
    func consume(_ chunk: String) {
        let text = partialLine + chunk
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        partialLine = String(lines.removeLast())
        for line in lines {
            if let file = JSUnitProgress.finishedFile(line: String(line)) { finishedFiles.insert(file) }
        }
        output += chunk
        if output.utf8.count > 500_000 { output = String(output.suffix(400_000)) }
    }
}

enum JSUnitError: LocalizedError {
    case notInstalled(JSUnitFramework)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let f): tr("{1} is not installed in node_modules: run npm install first.", "\(f.displayName)")
        }
    }
}

/// Vitest / Jest: always on this Mac, from node_modules, in the project's queue (one run at a
/// time with PHP and Cypress). Results are stored with the E2E runs (framework "vitest" /
/// "jest"), coverage with the PHP coverage (language "js").
extension ProjectSession {
    var hasJSUnitBinary: Bool {
        guard let jsUnit else { return false }
        return FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(jsUnit.framework.binary).path)
    }

    func jsUnitStatus(_ test: DiscoveredTest) -> TestStatus {
        if let run = jsUnitRun, run.isActive, run.covers(test.file) {
            return run.phase == .queued ? .queued : .running
        }
        return jsUnitResults[test.id]?.testStatus ?? .notRun
    }

    var failedJSUnitFiles: [String] {
        Array(Set(jsUnitResults.values.filter { $0.status == .failed }.map(\.file))).sorted()
    }

    /// The JS run is newer than the PHP and Cypress ones (for the run bar).
    var jsUnitRunIsLatest: Bool {
        guard let js = jsUnitRun else { return false }
        if js.isActive { return true }
        if let php = currentRun, php.isActive || php.startedAt > js.startedAt { return false }
        if let c = cypressRun, c.isActive || c.startedAt > js.startedAt { return false }
        return true
    }

    /// Latest results of the project's runner (after a scan or a switch between Vitest and Jest).
    func restoreJSUnit() {
        guard let jsUnit else { jsUnitResults = [:]; return }
        jsUnitResults = (try? e2eStore?.latestOutcomes(projectId: projectID, framework: jsUnit.framework.rawValue)) ?? [:]
    }

    /// Runs `files` (nil = all) with Vitest / Jest.
    func runJSUnit(files: [String]?, title: String, coverage: Bool = false) async throws {
        guard let jsUnit else { return }
        guard hasJSUnitBinary else { throw JSUnitError.notInstalled(jsUnit.framework) }
        guard jsUnitRun?.isActive != true else { return }
        let id = UUID()
        let directory = paths.runDirectory(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let resultsFile = directory.appendingPathComponent("js-results.json")
        let coverageDirectory = coverage ? directory.appendingPathComponent("js-coverage", isDirectory: true) : nil
        var environment = await runtime.loginShellEnvironment()
        environment.merge(JSUnitCommand.environment) { _, new in new }
        let spec = ProcessSpec(executable: root.appendingPathComponent(jsUnit.framework.binary).path,
                               arguments: JSUnitCommand.arguments(jsUnit.framework, files: files, resultsFile: resultsFile.path,
                                                                  coverageDirectory: coverageDirectory?.path),
                               environment: environment, workingDirectory: root.path, timeout: .seconds(3600),
                               terminationGrace: .seconds(5))
        let state = JSUnitRunState(id: id, framework: jsUnit.framework, title: title, files: files,
                                   fileCount: files?.count ?? jsUnit.specs.count, commandLine: spec.commandLine,
                                   resultsFile: resultsFile, coverageDirectory: coverageDirectory)
        jsUnitRun = state
        let job = RunJob(id: id, resourceKey: "project-\(projectID)", steps: [RunJob.Step(role: .main, spec: spec)])
        await engine.submit(job) { [weak self] event in
            switch event {
            case .stepStarted:
                Task { @MainActor in state.phase = .running }
            case .stdout(let data), .stderr(let data):
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in state.consume(text) }
            case .finished(let outcome, let duration):
                Task { @MainActor in self?.finishJSUnit(state, outcome: outcome, duration: duration) }
            default: break
            }
        }
    }

    func stopJSUnit() async {
        guard let run = jsUnitRun, run.isActive else { return }
        await engine.cancel(run.id)
    }

    private func finishJSUnit(_ state: JSUnitRunState, outcome: RunOutcome, duration: Duration) {
        state.duration = duration
        let roots = [root.path, root.resolvingSymlinksInPath().path]
        var outcomes: [CypressOutcome] = []
        if let jsUnit, let data = try? Data(contentsOf: state.resultsFile),
           let report = JSUnitResults.parse(data, roots: roots) {
            outcomes = JSUnitResults.outcomes(report, catalog: jsUnit)
        }
        state.outcomes = outcomes
        for o in outcomes { jsUnitResults[o.id] = o }

        var status: E2ERun.Status
        switch outcome {
        case .completed(let code):
            status = outcomes.contains { $0.status == .failed } ? .failed : .passed
            if outcomes.isEmpty {
                status = code == 0 ? .passed : .couldNotRun
                if code != 0 {
                    state.detail = Self.jsUnitProblem(in: state.output) ?? tr("{1} exited with code {2} before running any test.", "\(state.framework.displayName)", "\(code)")
                }
            } else if code != 0, status == .passed {
                // All tests passed but the runner failed (coverage threshold, unhandled error…).
                status = .failed
                state.detail = Self.jsUnitProblem(in: state.output) ?? tr("{1} exited with code {2}.", "\(state.framework.displayName)", "\(code)")
            }
        case .cancelled: status = .cancelled
        case .timedOut:
            status = .failed
            state.detail = tr("Stopped after the 1 hour limit.")
        case .failedToRun(let message):
            status = .couldNotRun
            state.detail = message
        }
        state.phase = .finished(status)

        // Coverage (Clover written by Istanbul / v8).
        var coverageReport: CoverageReport?
        if let dir = state.coverageDirectory, status != .cancelled, status != .couldNotRun,
           let xml = try? String(contentsOf: dir.appendingPathComponent("clover.xml"), encoding: .utf8) {
            coverageReport = try? CoverageParser.parse(xml, paths: PathMapper(processRoot: root.resolvingSymlinksInPath().path,
                                                                                localRoot: root.path))
            state.lineCoverage = coverageReport?.lineRate
        }

        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let projectId = projectID, root = root, store = e2eStore, coverageStore = coverageStore, runtime = runtime
        let run = (title: state.title, files: state.files, startedAt: state.startedAt, detail: state.detail,
                   command: state.commandLine, id: state.id.uuidString, framework: state.framework)
        Task {
            let git = await GitService.resolved(using: runtime).snapshot(at: root.path)
            try? store?.save(E2ERun(id: run.id, projectId: projectId, framework: run.framework.rawValue, scopeTitle: run.title,
                                    specs: run.files, startedAt: run.startedAt, durationMs: ms, status: status, detail: run.detail,
                                    gitBranch: git?.branch, gitSha: git?.sha, command: run.command, outcomes: outcomes))
            if let coverageReport {
                _ = try? coverageStore?.save(coverageReport, runId: run.id, projectId: projectId, driver: run.framework.rawValue,
                                         language: "js")
            }
        }
        RunNotifier.jsUnitEnded(state, status: status, project: projectName)
    }

    /// The line of the runner's output explaining why nothing ran.
    static func jsUnitProblem(in output: String) -> String? {
        let lines = output.split(separator: "\n").map { ANSI.strip(String($0)).trimmingCharacters(in: .whitespaces) }
        let markers = ["No test files found", "No tests found", "Error:", "SyntaxError", "Cannot find module", "ERROR:",
                       "failed to load config", "Coverage for", "ERROR: Coverage"]
        return lines.first { line in markers.contains { line.hasPrefix($0) || line.contains($0) } }
    }
}
