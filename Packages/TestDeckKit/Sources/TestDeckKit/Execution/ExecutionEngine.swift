import DeckProcess
import Foundation

/// One run: optional pre commands, the test command, optional post commands.
public struct RunJob: Sendable, Identifiable {
    public enum StepRole: String, Sendable { case pre, main, post }

    public struct Step: Sendable {
        public var role: StepRole
        public var spec: ProcessSpec
        /// Run when the step is stopped or times out, to stop work the local process does not
        /// own (a test process inside a container).
        public var stop: ProcessSpec?
        /// Internal steps (orphan cleanup) are not echoed as commands.
        public var isHousekeeping: Bool
        /// Shown in the console before the step ("Step 2/3 · Feature").
        public var label: String?
        public init(role: StepRole, spec: ProcessSpec, stop: ProcessSpec? = nil, isHousekeeping: Bool = false, label: String? = nil) {
            self.role = role
            self.spec = spec
            self.stop = stop
            self.isHousekeeping = isHousekeeping
            self.label = label
        }
    }

    public let id: UUID
    /// Runs with the same key never overlap (they share database, cache, files): one key per project.
    public let resourceKey: String
    public let steps: [Step]
    /// With several test steps: skip the remaining ones after a failing step.
    public let stopOnFailure: Bool

    public init(id: UUID = UUID(), resourceKey: String, steps: [Step], stopOnFailure: Bool = false) {
        self.id = id
        self.resourceKey = resourceKey
        self.steps = steps
        self.stopOnFailure = stopOnFailure
    }
}

/// Final state of a run (tests may pass or fail; this is about the process).
public enum RunOutcome: Sendable, Equatable {
    /// The test command exited: 0 = all passed, 1 = failures, 2 = errors (PHPUnit / Pest).
    case completed(exitCode: Int32)
    case cancelled
    case timedOut
    /// A pre command failed or the test command could not start.
    case failedToRun(String)
}

public enum RunEvent: Sendable {
    case queued(position: Int)
    case stepStarted(role: RunJob.StepRole, label: String?, commandLine: String)
    case stdout(Data)
    case stderr(Data)
    case stepFinished(role: RunJob.StepRole, result: ProcessResult)
    case finished(RunOutcome, duration: Duration)
}

/// Runs jobs. Jobs with the same `resourceKey` are queued and run one at a time; different
/// keys run concurrently. Cancellation stops the current process group, skips the remaining
/// steps (post commands included) and removes the job from the queue.
public actor ExecutionEngine {
    public typealias Handler = @Sendable (RunEvent) -> Void

    private struct Entry {
        var job: RunJob
        var handler: Handler
    }

    private var queues: [String: [Entry]] = [:]
    private var running: [String: (id: UUID, handle: ProcessHandle?, stop: ProcessSpec?)] = [:]
    private var cancelled: Set<UUID> = []

    public init() {}

    /// Enqueues a job. Events are delivered on an arbitrary thread, in order.
    public func submit(_ job: RunJob, handler: @escaping Handler) {
        let key = job.resourceKey
        queues[key, default: []].append(Entry(job: job, handler: handler))
        if running[key] == nil {
            startNext(key)
        } else {
            handler(.queued(position: queues[key]!.count))
        }
    }

    public func cancel(_ id: UUID) {
        cancelled.insert(id)
        for (key, var queue) in queues {
            if let index = queue.firstIndex(where: { $0.job.id == id }) {
                let entry = queue.remove(at: index)
                queues[key] = queue
                entry.handler(.finished(.cancelled, duration: .zero))
                cancelled.remove(id)
                return
            }
        }
        for (_, current) in running where current.id == id {
            current.handle?.terminate()
            if let stop = current.stop { Task { _ = try? await ProcessRunner.capture(stop) } }
        }
    }

    public func isBusy(_ resourceKey: String) -> Bool {
        running[resourceKey] != nil
    }

    // MARK: - Internals

    private func startNext(_ key: String) {
        guard running[key] == nil, var queue = queues[key], !queue.isEmpty else { return }
        let entry = queue.removeFirst()
        queues[key] = queue
        running[key] = (entry.job.id, nil, nil)
        Task { await self.execute(entry, key: key) }
    }

    private func setHandle(_ handle: ProcessHandle?, stop: ProcessSpec?, key: String, id: UUID) {
        guard running[key]?.id == id else { return }
        running[key]?.handle = handle
        running[key]?.stop = stop
        if let stop {
            if handle != nil { RemoteStops.shared.insert(id, stop) } else { RemoteStops.shared.remove(id) }
        }
    }

    private func execute(_ entry: Entry, key: String) async {
        let clock = ContinuousClock()
        let start = clock.now
        let id = entry.job.id
        let emit = entry.handler
        var outcome: RunOutcome = .failedToRun("No test command")
        var worstExit: Int32?
        var skipMain = false

        stepLoop: for step in entry.job.steps {
            if cancelled.contains(id) { outcome = .cancelled; break }
            if step.role == .main && skipMain { continue }
            if !step.isHousekeeping { emit(.stepStarted(role: step.role, label: step.label, commandLine: step.spec.commandLine)) }
            let handle: ProcessHandle
            do {
                handle = try ProcessRunner.start(step.spec)
            } catch {
                let message = error.localizedDescription
                emit(.stderr(Data("\(message)\n".utf8)))
                if step.role == .post { continue }
                outcome = .failedToRun(message)
                break
            }
            setHandle(handle, stop: step.stop, key: key, id: id)
            // A cancel that arrived between start and setHandle.
            if cancelled.contains(id) { handle.terminate() }

            var result: ProcessResult?
            for await event in handle.events {
                switch event {
                case .stdout(let d): emit(.stdout(d))
                case .stderr(let d): emit(.stderr(d))
                case .exited(let r): result = r
                case .started: break
                }
            }
            setHandle(nil, stop: step.stop, key: key, id: id)
            guard let result else { continue }
            if let stop = step.stop, result.termination != .exited {
                // Stopped or timed out locally: make sure nothing keeps running in the container.
                _ = try? await ProcessRunner.capture(stop)
            }
            if step.isHousekeeping { continue }
            emit(.stepFinished(role: step.role, result: result))

            switch (step.role, result.termination) {
            case (_, .cancelled):
                outcome = .cancelled
                break stepLoop
            case (.main, .timedOut):
                outcome = .timedOut
            case (.pre, .timedOut):
                outcome = .failedToRun("Pre command timed out: \(step.spec.commandLine)")
                break stepLoop
            case (.pre, .exited) where result.exitCode != 0:
                outcome = .failedToRun("Pre command failed (exit \(result.exitCode.map(String.init) ?? "signal")): \(step.spec.commandLine)")
                break stepLoop
            case (.main, .exited):
                guard let code = result.exitCode else {
                    outcome = .failedToRun("Terminated by signal \(result.signal ?? 0)")
                    break stepLoop
                }
                // Several test steps: the run fails if any step failed (keep the first non-zero code).
                if worstExit == nil || worstExit == 0 { worstExit = code }
                outcome = .completed(exitCode: worstExit!)
                if code != 0 && entry.job.stopOnFailure { skipMain = true }
            default:
                break // post commands never change the outcome
            }
        }

        cancelled.remove(id)
        running[key] = nil
        emit(.finished(outcome, duration: clock.now - start))
        startNext(key)
    }
}

/// Stop commands of steps running right now, so they can be run when the app quits.
public final class RemoteStops: @unchecked Sendable {
    public static let shared = RemoteStops()
    private let lock = NSLock()
    private var specs: [UUID: ProcessSpec] = [:]

    func insert(_ id: UUID, _ spec: ProcessSpec) { lock.lock(); specs[id] = spec; lock.unlock() }
    func remove(_ id: UUID) { lock.lock(); specs[id] = nil; lock.unlock() }

    /// Runs every pending stop command and waits (bounded) for them: for app termination.
    public func runAllSynchronously(timeout: TimeInterval = 8) {
        lock.lock()
        let all = Array(specs.values)
        specs.removeAll()
        lock.unlock()
        let processes: [Process] = all.compactMap { spec in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: spec.executable)
            p.arguments = spec.arguments
            if let env = spec.environment { p.environment = env }
            if let cwd = spec.workingDirectory { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return (try? p.run()) != nil ? p : nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, processes.contains(where: \.isRunning) { usleep(50_000) }
    }
}

/// Removes ANSI escape sequences (colors, cursor moves) from terminal output.
public enum ANSI {
    public static func strip(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return text.replacingOccurrences(of: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*\x07|[@-Z\\-_])"#, with: "", options: .regularExpression)
    }
}
