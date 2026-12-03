import DeckGit
import Foundation
import Observation
import TestDeckKit

/// A Pint execution started from the Quality page.
@MainActor
@Observable
final class QualityRunState: Identifiable {
    enum Phase: Equatable {
        case queued
        case running
        case finished(QualityRun.Status)
    }

    let id: UUID
    let mode: PintReport.Mode
    /// Files passed to Pint (empty = whole project).
    let files: [String]
    let profileName: String
    let commandLine: String
    let startedAt = Date()
    var phase: Phase = .queued
    private(set) var report: PintReport?
    private(set) var problem: String?
    private(set) var duration: Duration?

    var isActive: Bool {
        if case .finished = phase { return false }
        return true
    }

    init(id: UUID, mode: PintReport.Mode, files: [String], profileName: String, commandLine: String) {
        self.id = id
        self.mode = mode
        self.files = files
        self.profileName = profileName
        self.commandLine = commandLine
    }

    func finish(_ status: QualityRun.Status, report: PintReport?, problem: String?, duration: Duration) {
        self.report = report
        self.problem = problem
        self.duration = duration
        phase = .finished(status)
    }
}

/// Collects a process's output from the engine's thread.
nonisolated final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func append(stdout data: Data) { lock.withLock { out.append(data) } }
    func append(stderr data: Data) { lock.withLock { err.append(data) } }
    func take() -> (String, String) {
        lock.withLock { (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self)) }
    }
}

enum QualityError: LocalizedError {
    case pintNotInstalled

    var errorDescription: String? {
        switch self {
        case .pintNotInstalled: tr("Laravel Pint is not installed in this project (composer require laravel/pint --dev).")
        }
    }
}

/// Laravel Pint: check (`--test`, writes nothing) and fix (rewrites files, only on request).
/// Runs in the project's queue, so it never overlaps a test run, with the default profile
/// (local PHP or inside the container).
extension ProjectSession {
    var hasPint: Bool { report?.framework(.pint) != nil }
    var isGitRepository: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) }

    /// The check to show: this session's last check, or the stored one.
    var currentPintCheck: (report: PintReport, date: Date, profile: String?)? {
        if let run = pintRun, run.mode == .check, let report = run.report { return (report, run.startedAt, run.profileName) }
        if let stored = latestPintCheck, let report = stored.report { return (report, stored.startedAt, stored.profileName) }
        return nil
    }

    func runPint(_ mode: PintReport.Mode, files: [String] = [], dirty: Bool = false) async throws {
        guard hasPint else { throw QualityError.pintNotInstalled }
        guard let profile = defaultProfile else { throw RunError.noProfile }
        guard pintRun?.isActive != true else { return }
        let builder = await commandBuilder(for: profile)
        let id = UUID()
        let tracked = try builder.trackedTool(PintCommand.binary, PintCommand.arguments(mode: mode, files: files, dirty: dirty),
                                              owner: "project\(projectID)", runID: "pint-\(id.uuidString)",
                                              timeout: .seconds(900), profileArguments: false)
        let state = QualityRunState(id: id, mode: mode, files: files, profileName: profile.name, commandLine: tracked.run.commandLine)
        pintRun = state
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
                    self?.finishPint(state, outcome: outcome, duration: duration, stdout: out, stderr: err, mapper: mapper)
                }
            default: break
            }
        }
    }

    func stopPint() async {
        guard let run = pintRun, run.isActive else { return }
        await engine.cancel(run.id)
    }

    private func finishPint(_ state: QualityRunState, outcome: RunOutcome, duration: Duration,
                            stdout: String, stderr: String, mapper: PathMapper) {
        var status: QualityRun.Status
        var report: PintReport?
        var problem: String?
        switch outcome {
        case .cancelled:
            status = .cancelled
        case .timedOut:
            status = .failed
            problem = tr("Pint did not finish within 15 minutes.")
        case .failedToRun(let reason):
            status = .failed
            problem = reason
        case .completed(let code):
            do {
                report = try PintCommand.parse(stdout: stdout, stderr: stderr, mode: state.mode, paths: mapper)
                status = report!.isClean ? .clean : .issues
            } catch {
                status = .failed
                problem = tr("Pint exited with code {1}. ", "\(code)") + (error.localizedDescription)
            }
        }
        // A fix changes files: what is left is known after a new check.
        if state.mode == .fix, status == .issues, report?.errors.isEmpty == true { status = .clean }
        state.finish(status, report: report, problem: problem, duration: duration)

        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let projectId = projectID
        let root = root
        let store = qualityStore
        let runtime = runtime
        Task {
            let git = await GitService.resolved(using: runtime).snapshot(at: root.path)
            try? store?.save(QualityRun(id: state.id.uuidString, projectId: projectId, mode: state.mode, startedAt: state.startedAt,
                                        durationMs: ms, status: status, detail: problem, profileName: state.profileName,
                                        gitBranch: git?.branch, gitSha: git?.sha, report: report))
        }
        if state.mode == .fix, status != .failed, status != .cancelled {
            Task { try? await runPint(.check) }
        }
    }
}
