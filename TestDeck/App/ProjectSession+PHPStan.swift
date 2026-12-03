import DeckGit
import Foundation
import Observation
import TestDeckKit

/// A PHPStan analysis started from the Quality page.
@MainActor
@Observable
final class PHPStanRunState: Identifiable {
    enum Phase: Equatable {
        case queued
        case running
        case finished(QualityRun.Status)
    }

    let id: UUID
    let profileName: String
    let commandLine: String
    let startedAt = Date()
    var phase: Phase = .queued
    private(set) var report: PHPStanReport?
    private(set) var problem: String?
    private(set) var duration: Duration?

    var isActive: Bool {
        if case .finished = phase { return false }
        return true
    }

    init(id: UUID, profileName: String, commandLine: String) {
        self.id = id
        self.profileName = profileName
        self.commandLine = commandLine
    }

    func finish(_ status: QualityRun.Status, report: PHPStanReport?, problem: String?, duration: Duration) {
        self.report = report
        self.problem = problem
        self.duration = duration
        phase = .finished(status)
    }
}

/// PHPStan / Larastan: read-only analysis of the whole project (the paths of phpstan.neon), in
/// the project's queue with the default profile (local PHP or inside the container). Each
/// analysis is compared with the previous complete one: new and fixed errors.
extension ProjectSession {
    /// PHPStan or Larastan (a PHPStan extension: same binary).
    var phpstanFramework: DetectedFramework? { report?.framework(.larastan) ?? report?.framework(.phpstan) }
    var hasPHPStan: Bool { phpstanFramework != nil }
    var phpstanConfig: PHPStanConfig? { PHPStanConfig.read(root: root) }

    /// The analysis to show: this session's last one, or the stored one.
    var currentPHPStan: (report: PHPStanReport, date: Date, profile: String?)? {
        if let run = phpstanRun, let report = run.report { return (report, run.startedAt, run.profileName) }
        if let stored = latestPHPStan, let report = stored.analysis { return (report, stored.startedAt, stored.profileName) }
        return nil
    }

    func runPHPStan() async throws {
        guard hasPHPStan else { throw PHPStanRunError.notInstalled }
        guard let config = phpstanConfig else { throw PHPStanRunError.noConfig }
        guard let profile = defaultProfile else { throw RunError.noProfile }
        guard phpstanRun?.isActive != true else { return }
        let builder = await commandBuilder(for: profile)
        let id = UUID()
        let tracked = try builder.trackedTool(PHPStanCommand.binary, PHPStanCommand.arguments(),
                                              owner: "project\(projectID)", runID: "phpstan-\(id.uuidString)",
                                              timeout: .seconds(1800), profileArguments: false)
        let state = PHPStanRunState(id: id, profileName: profile.name, commandLine: tracked.run.commandLine)
        phpstanRun = state
        let mapper = PathMapper(processRoot: builder.projectPath, localRoot: root.path, links: vendorLinks)
        let box = OutputBox()
        let job = RunJob(id: id, resourceKey: "project-\(projectID)",
                         steps: [RunJob.Step(role: .main, spec: tracked.run, stop: tracked.stop)])
        await engine.submit(job) { [weak self] event in
            switch event {
            case .stdout(let d): box.append(stdout: d)
            case .stderr(let d): box.append(stderr: d)
            case .stepStarted: Task { @MainActor in state.phase = .running }
            case .finished(let outcome, let duration):
                let (out, err) = box.take()
                Task { @MainActor in
                    self?.finishPHPStan(state, outcome: outcome, duration: duration, stdout: out, stderr: err,
                                        mapper: mapper, config: config)
                }
            default: break
            }
        }
    }

    func stopPHPStan() async {
        guard let run = phpstanRun, run.isActive else { return }
        await engine.cancel(run.id)
    }

    private func finishPHPStan(_ state: PHPStanRunState, outcome: RunOutcome, duration: Duration,
                               stdout: String, stderr: String, mapper: PathMapper, config: PHPStanConfig) {
        var status: QualityRun.Status
        var report: PHPStanReport?
        var problem: String?
        switch outcome {
        case .cancelled:
            status = .cancelled
        case .timedOut:
            status = .failed
            problem = tr("PHPStan did not finish within 30 minutes.")
        case .failedToRun(let reason):
            status = .failed
            problem = reason
        case .completed(let code):
            do {
                var parsed = try PHPStanCommand.parse(stdout: stdout, stderr: stderr, paths: mapper)
                parsed.config = config
                for i in parsed.issues.indices {
                    parsed.issues[i].tip = parsed.issues[i].tip?.replacingOccurrences(of: "%configurationFile%", with: config.file)
                }
                if let previous = try? qualityStore?.latestComplete(projectId: projectID, tool: PHPStanCommand.tool),
                   let before = previous.analysis {
                    parsed = parsed.compared(with: before, at: previous.startedAt)
                }
                report = parsed
                status = parsed.isClean ? .clean : .issues
            } catch {
                status = .failed
                problem = tr("PHPStan exited with code {1}. ", "\(code)") + error.localizedDescription
            }
        }
        state.finish(status, report: report, problem: problem, duration: duration)

        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let projectId = projectID, root = root, store = qualityStore, runtime = runtime
        Task {
            let git = await GitService.resolved(using: runtime).snapshot(at: root.path)
            try? store?.save(QualityRun(id: state.id.uuidString, projectId: projectId, tool: PHPStanCommand.tool, mode: .check,
                                        startedAt: state.startedAt, durationMs: ms, status: status, detail: problem,
                                        profileName: state.profileName, gitBranch: git?.branch, gitSha: git?.sha,
                                        report: nil, analysis: report))
        }
    }
}

enum PHPStanRunError: LocalizedError {
    case notInstalled
    case noConfig

    var errorDescription: String? {
        switch self {
        case .notInstalled: tr("PHPStan is not installed in this project (composer require --dev larastan/larastan).")
        case .noConfig: tr("There is no phpstan.neon: PHPStan needs one to know which paths to analyse and at which level.")
        }
    }
}
