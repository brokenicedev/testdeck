import DeckProcess
import Foundation
import Observation
import TestDeckKit

/// A pipeline in progress: the steps of a run configuration that mixes tests with Pint,
/// PHPStan and commands, then the Quality Gate.
@MainActor
@Observable
final class PipelineRunState: Identifiable {
    enum StepStatus: Equatable {
        case pending, running, passed, failed, skipped
        /// Waiting for the database confirmation of a test step.
        case needsConfirmation
    }

    struct Step: Identifiable {
        let id: Int
        let kind: RunConfiguration.Step.Kind
        let title: String
        var status: StepStatus = .pending
        var detail: String?
        var duration: Duration?
    }

    enum Phase: Equatable {
        case running
        case finished(passed: Bool)
        case stopped
    }

    let id = UUID()
    let configurationID: Int64?
    let name: String
    let applyGate: Bool
    let startedAt = Date()
    var steps: [Step]
    var phase: Phase = .running
    var gate: GateResult?
    /// Output of the command steps (tests, Pint and PHPStan have their own pages).
    private(set) var log = ""
    @ObservationIgnored var stopRequested = false
    /// What Stop cancels now.
    @ObservationIgnored var current: (() async -> Void)?

    var isActive: Bool { phase == .running }

    init(configuration: RunConfiguration) {
        configurationID = configuration.id
        name = configuration.name
        applyGate = configuration.applyGate
        steps = configuration.segments.enumerated().map { i, segment in
            let kind = segment[0].kind
            let title = kind == .tests && segment.count > 1 ? segment.map(\.title).joined(separator: " + ") : segment[0].title
            return Step(id: i, kind: kind, title: title)
        }
    }

    func appendLog(_ text: String) {
        log += text
        if log.utf8.count > 300_000 { log = String(log.suffix(200_000)) }
    }
}

/// Output of a command step, collected from the engine's thread.
nonisolated private final class CommandOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.withLock { data.append(d) } }
    func take() -> String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

extension ProjectSession {
    /// Runs a pipeline: each step after the previous one ends; with "stop at the first
    /// failure" the rest is skipped. Consecutive test steps are one test run. Pint only checks
    /// (`--test`), PHPStan only reads: nothing in the project is changed by TestDeck.
    func runPipeline(_ configuration: RunConfiguration) {
        guard pipelineRun?.isActive != true else { return }
        let state = PipelineRunState(configuration: configuration)
        pipelineRun = state
        Task { await execute(state, configuration) }
    }

    func stopPipeline() async {
        guard let state = pipelineRun, state.isActive else { return }
        state.stopRequested = true
        await state.current?()
    }

    private func execute(_ state: PipelineRunState, _ configuration: RunConfiguration) async {
        var failed = false
        var lastTestRecord: (record: RunRecord, coversAll: Bool)?
        for (index, segment) in configuration.segments.enumerated() {
            if state.stopRequested { break }
            if failed && configuration.stopOnFailure {
                state.steps[index].status = .skipped
                state.steps[index].detail = tr("A previous step failed")
                continue
            }
            state.steps[index].status = .running
            let clock = ContinuousClock.now
            let (status, detail): (PipelineRunState.StepStatus, String?)
            switch segment[0].kind {
            case .tests:
                let result = await runTests(segment, of: configuration, state: state)
                (status, detail) = (result.status, result.detail)
                if let record = result.record { lastTestRecord = (record, segment.contains { $0.scope == .all }) }
            case .pint: (status, detail) = await runPintStep(state)
            case .phpstan: (status, detail) = await runPHPStanStep(state)
            case .command: (status, detail) = await runCommand(segment[0].command ?? "", state: state)
            case .jsTests: (status, detail) = await runJSTestsStep(state, coverage: configuration.collectCoverage)
            }
            state.steps[index].status = state.stopRequested && status != .passed ? .skipped : status
            state.steps[index].detail = state.stopRequested && status != .passed ? tr("Stopped") : detail
            state.steps[index].duration = ContinuousClock.now - clock
            if status == .needsConfirmation { state.stopRequested = true }
            if status == .failed { failed = true }
        }
        state.current = nil
        for i in state.steps.indices where state.steps[i].status == .pending {
            state.steps[i].status = .skipped
            state.steps[i].detail = state.stopRequested ? tr("Stopped") : nil
        }
        if state.stopRequested {
            state.phase = .stopped
            return
        }
        if configuration.applyGate {
            // The gate's "full run" is this pipeline's run of all the tests, when it has one.
            let full = lastTestRecord?.coversAll == true ? lastTestRecord?.record : nil
            let coverage = full.flatMap { r in coverageSummaries.first { $0.runId == r.id }?.lineRate }
            state.gate = qualityGate(lastFullRun: full, coverage: coverage)
        }
        let gateOK = state.gate.map { $0.status != .failed } ?? true
        state.phase = .finished(passed: !failed && gateOK)
    }

    // MARK: Steps

    private func runTests(_ steps: [RunConfiguration.Step], of configuration: RunConfiguration,
                          state: PipelineRunState) async -> (status: PipelineRunState.StepStatus, detail: String?, record: RunRecord?) {
        var sub = configuration
        sub.steps = steps
        sub.applyGate = false
        let before = runs.last?.id
        do {
            try await start(.configuration(sub), coverage: configuration.collectCoverage, confirmed: false, profile: nil)
        } catch {
            return (.failed, error.localizedDescription, nil)
        }
        if pendingConfirmation != nil {
            return (.needsConfirmation, tr("The tests may reset a database: confirm on the Tests page, then run the pipeline again"), nil)
        }
        guard let run = runs.last, run.id != before else { return (.failed, tr("The tests did not start"), nil) }
        state.current = { [weak self] in await self?.stop() }
        // Saved to the history right after it ends; give up waiting after a few seconds.
        var waitedAfterEnd = 0
        while !savedRunIDs.contains(run.id) {
            if !run.isActive { waitedAfterEnd += 1; if waitedAfterEnd > 30 { break } }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let record = try? historyStore?.runs(projectId: projectID).first { $0.id == run.id.uuidString }
        guard let record else { return (.failed, tr("The run did not complete"), nil) }
        switch record.status {
        case .passed: return (.passed, tr("{1} passed", "\(record.passed)"), record)
        case .failed: return (.failed, tr("{1} of {2} failed", "\(record.failures)", "\(record.total)"), record)
        default: return (.failed, record.statusDetail ?? record.status.rawValue, record)
        }
    }

    private func runPintStep(_ state: PipelineRunState) async -> (PipelineRunState.StepStatus, String?) {
        guard hasPint else { return (.skipped, tr("Pint is not installed")) }
        do { try await runPint(.check) } catch { return (.failed, error.localizedDescription) }
        guard let run = pintRun else { return (.failed, tr("Pint did not start")) }
        state.current = { [weak self] in await self?.stopPint() }
        while run.isActive { try? await Task.sleep(for: .milliseconds(200)) }
        switch run.phase {
        case .finished(.clean): return (.passed, tr("Nothing to fix"))
        case .finished(.issues):
            let n = run.report?.files.count ?? 0
            return (.failed, n == 1 ? tr("1 file to fix") : tr("{1} files to fix", "\(n)"))
        default: return (.failed, run.problem ?? tr("Pint did not complete"))
        }
    }

    private func runPHPStanStep(_ state: PipelineRunState) async -> (PipelineRunState.StepStatus, String?) {
        guard hasPHPStan else { return (.skipped, tr("PHPStan is not installed")) }
        do { try await runPHPStan() } catch { return (.failed, error.localizedDescription) }
        guard let run = phpstanRun else { return (.failed, tr("PHPStan did not start")) }
        state.current = { [weak self] in await self?.stopPHPStan() }
        while run.isActive { try? await Task.sleep(for: .milliseconds(200)) }
        guard case .finished(let status) = run.phase, let report = run.report else {
            return (.failed, run.problem ?? tr("PHPStan did not complete"))
        }
        if status == .clean { return (.passed, tr("No errors")) }
        let n = report.issues.count
        let text = trCount(n, one: "{1} error", other: "{1} errors")
        // Known errors (in the previous analysis too) do not fail the pipeline: the gate's rule.
        if let c = report.comparison {
            return c.newCount == 0 ? (.passed, text + tr(", none new")) : (.failed, text + tr(", {1} new", "\(c.newCount)"))
        }
        return (.failed, text)
    }

    private func runJSTestsStep(_ state: PipelineRunState, coverage: Bool) async -> (PipelineRunState.StepStatus, String?) {
        guard let jsUnit else { return (.skipped, tr("No Vitest or Jest in this project")) }
        let name = jsUnit.framework.displayName
        do { try await runJSUnit(files: nil, title: tr("All {1} tests", "\(name)"), coverage: coverage) } catch { return (.failed, error.localizedDescription) }
        guard let run = jsUnitRun else { return (.failed, tr("{1} did not start", "\(name)")) }
        state.current = { [weak self] in await self?.stopJSUnit() }
        while run.isActive { try? await Task.sleep(for: .milliseconds(200)) }
        let passed = run.outcomes.filter { $0.status == .passed }.count
        let failed = run.outcomes.filter { $0.status == .failed }.count
        guard case .finished(let status) = run.phase else { return (.failed, nil) }
        switch status {
        case .passed: return (.passed, tr("{1} passed", "\(passed)"))
        case .failed: return (.failed, failed > 0 ? tr("{1} of {2} failed", "\(failed)", "\(run.outcomes.count)") : run.detail ?? tr("{1} failed", "\(name)"))
        case .cancelled: return (.failed, tr("Stopped"))
        case .couldNotRun: return (.failed, run.detail ?? tr("{1} could not run", "\(name)"))
        }
    }

    /// A shell command in the project root, on this Mac, with the login shell's environment
    /// (npm, pnpm, node from nvm…), in the project's queue.
    private func runCommand(_ command: String, state: PipelineRunState) async -> (PipelineRunState.StepStatus, String?) {
        let environment = await runtime.loginShellEnvironment()
        let shell = environment["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let spec = ProcessSpec(executable: shell, arguments: ["-c", command], environment: environment,
                               workingDirectory: root.path, timeout: .seconds(3600), terminationGrace: .seconds(5))
        let id = UUID()
        let output = CommandOutput()
        state.appendLog("$ \(command)\n")
        let (stream, continuation) = AsyncStream<RunOutcome>.makeStream()
        let job = RunJob(id: id, resourceKey: "project-\(projectID)", steps: [RunJob.Step(role: .main, spec: spec)])
        state.current = { [engine] in await engine.cancel(id) }
        await engine.submit(job) { event in
            switch event {
            case .stdout(let d), .stderr(let d): output.append(d)
            case .finished(let outcome, _):
                continuation.yield(outcome)
                continuation.finish()
            default: break
            }
        }
        var outcome: RunOutcome = .cancelled
        for await o in stream { outcome = o }
        let text = output.take()
        state.appendLog(text.hasSuffix("\n") || text.isEmpty ? text : text + "\n")
        let lastLine = text.split(separator: "\n").last.map(String.init)
        switch outcome {
        case .completed(let code):
            return code == 0 ? (.passed, nil) : (.failed, tr("Exit code {1}", "\(code)") + (lastLine.map { ": \($0)" } ?? ""))
        case .cancelled: return (.failed, tr("Stopped"))
        case .timedOut: return (.failed, tr("Did not finish within an hour"))
        case .failedToRun(let reason): return (.failed, reason)
        }
    }
}

extension ProjectSession {
    func newPreCommitCheck() -> RunConfiguration {
        RunConfiguration.preCommitCheck(projectId: projectID, hasPint: hasPint, hasPHPStan: hasPHPStan, hasJSTests: jsUnit != nil)
    }

    /// The saved "Pre-commit check", created the first time; then runs it.
    func runPreCommitCheck() throws {
        let existing = configurations.first { $0.name == RunConfiguration.preCommitName }
        let configuration = try existing ?? configurationStoreSave(newPreCommitCheck())
        runPipeline(configuration)
    }

    private func configurationStoreSave(_ c: RunConfiguration) throws -> RunConfiguration {
        guard let configurationStore else { return c }
        return try configurationStore.save(c)
    }
}
