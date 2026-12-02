import DeckProcess
import Foundation

/// Collects the events of one run (engine thread) for the UI (main thread):
/// raw output to files, console lines, live + final results. Thread-safe.
public final class RunOutputCollector: @unchecked Sendable {
    public enum Stream: Sendable, Equatable { case stdout, stderr, info }

    public enum Status: Sendable, Equatable {
        case queued(position: Int)
        case running
        case passed
        case failed(exitCode: Int32)
        /// The runner itself failed (exit code ≥ 2 with no failing test: configuration, fatal error…).
        case runnerError(exitCode: Int32)
        case cancelled
        case timedOut
        case couldNotRun(String)

        public var isActive: Bool {
            switch self {
            case .queued, .running: true
            default: false
            }
        }
    }

    public enum Item: Sendable, Equatable {
        case lines(Stream, [String])
        case status(Status)
        case finished(Status, Duration)
    }

    public struct Batch: Sendable {
        public var items: [Item]
        /// Present when results changed since the previous batch.
        public var results: RunResults?
        /// Code coverage of the run, once its steps reported it.
        public var coverage: CoverageReport?
    }

    private let lock = NSLock()
    private var pending: [Item] = []
    private var stdoutSplitter = LineSplitter()
    private var stderrSplitter = LineSplitter()
    private var stderrDemux = StructuredStderr()
    private var results: RunResults
    private var resultsChanged = false
    private var mainSteps = 0
    private var coverage: CoverageReport?
    private var coverageChanged = false
    private let paths: PathMapper
    private let directory: URL?
    private let stdoutFile: FileHandle?
    private let stderrFile: FileHandle?
    private let teamCityFile: FileHandle?

    /// `directory`: where raw output is written (`stdout.log`, `stderr.log`, `teamcity.log`,
    /// `junit.xml`); nil keeps everything in memory (tests).
    public init(matcher: ResultMatcher, directory: URL?) {
        results = RunResults(matcher: matcher)
        paths = matcher.paths
        self.directory = directory
        func open(_ name: String) -> FileHandle? {
            guard let directory else { return nil }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try? FileHandle(forWritingTo: url)
        }
        stdoutFile = open("stdout.log")
        stderrFile = open("stderr.log")
        teamCityFile = open("teamcity.log")
    }

    deinit {
        try? stdoutFile?.close()
        try? stderrFile?.close()
        try? teamCityFile?.close()
    }

    public var handler: ExecutionEngine.Handler {
        { [self] event in record(event) }
    }

    public func record(_ event: RunEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .queued(let position):
            pending.append(.status(.queued(position: position)))
        case .stepStarted(let role, let label, let commandLine):
            if role == .main { pending.append(.status(.running)) }
            if let label { pending.append(.lines(.info, ["", "▶ \(label)"])) }
            pending.append(.lines(.info, ["\(role == .main ? "$" : "[\(role.rawValue)] $") \(commandLine)"]))
        case .stdout(let data):
            try? stdoutFile?.write(contentsOf: data)
            pending.append(.lines(.stdout, stdoutSplitter.append(data).map(ANSI.strip)))
        case .stderr(let data):
            try? stderrFile?.write(contentsOf: data)
            routeStderr(stderrSplitter.append(data))
        case .stepFinished(let role, let result):
            flushPartialLines()
            // Each test step writes its own JUnit report: read it now, before the next step.
            if role == .main {
                applyJUnit(stepIndex: mainSteps)
                applyCoverage(stepIndex: mainSteps)
                mainSteps += 1
            }
            if role != .main, !result.succeeded {
                pending.append(.lines(.info, ["[\(role.rawValue)] exited with \(result.exitCode.map(String.init) ?? "signal \(result.signal ?? 0)")"]))
            }
        case .finished(let outcome, let duration):
            flushPartialLines()
            finishResults(outcome)
            let status: Status
            switch outcome {
            case .completed(0): status = .passed
            case .completed(let code) where code == 1 || results.outcomes.contains(where: { $0.status.isFailure }):
                status = .failed(exitCode: code)
            case .completed(let code): status = .runnerError(exitCode: code)
            case .cancelled: status = .cancelled
            case .timedOut: status = .timedOut
            case .failedToRun(let message): status = .couldNotRun(message)
            }
            if case .couldNotRun(let message) = status { pending.append(.lines(.stderr, [message])) }
            pending.append(.finished(status, duration))
        }
    }

    /// Everything collected since the last call.
    public func take() -> Batch {
        lock.lock()
        defer { lock.unlock() }
        let batch = Batch(items: pending, results: resultsChanged ? results : nil, coverage: coverageChanged ? coverage : nil)
        pending.removeAll()
        resultsChanged = false
        coverageChanged = false
        return batch
    }

    // MARK: - Internals

    private func flushPartialLines() {
        if let rest = stdoutSplitter.flush() { pending.append(.lines(.stdout, [ANSI.strip(rest)])) }
        if let rest = stderrSplitter.flush() { routeStderr([rest]) }
    }

    /// TeamCity lines feed the results, JUnit is collected, the rest goes to the console.
    private func routeStderr(_ lines: [String]) {
        var plain: [String] = []
        for line in lines {
            switch stderrDemux.consume(line) {
            case .teamCity(let message)?:
                try? teamCityFile?.write(contentsOf: Data((line + "\n").utf8))
                results.apply(message)
                resultsChanged = true
            case .plain(let text)?:
                plain.append(ANSI.strip(text))
            case nil:
                break
            }
        }
        if !plain.isEmpty { pending.append(.lines(.stderr, plain)) }
    }

    /// The coverage report a test step wrote on stderr (`--coverage-clover php://stderr`).
    private func applyCoverage(stepIndex: Int) {
        let xml = stderrDemux.takeCoverage()
        guard !xml.isEmpty else { return }
        if let directory {
            try? xml.write(to: directory.appendingPathComponent(stepIndex == 0 ? "clover.xml" : "clover-\(stepIndex + 1).xml"),
                           atomically: true, encoding: .utf8)
        }
        do {
            let report = try CoverageParser.parse(xml, paths: paths)
            coverage = coverage.map { $0.merged(with: report) } ?? report
            coverageChanged = true
        } catch {
            pending.append(.lines(.info, ["Could not read the coverage report: \(error)"]))
        }
    }

    private func applyJUnit(stepIndex: Int) {
        let xml = stderrDemux.takeJUnit()
        guard !xml.isEmpty else { return }
        if let directory {
            let name = stepIndex == 0 ? "junit.xml" : "junit-\(stepIndex + 1).xml"
            try? xml.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        do {
            results.apply(junit: try JUnitParser.parse(xml))
            resultsChanged = true
        } catch {
            pending.append(.lines(.info, ["Could not read the JUnit report: \(error)"]))
        }
    }

    private func finishResults(_ outcome: RunOutcome) {
        applyJUnit(stepIndex: mainSteps)
        applyCoverage(stepIndex: mainSteps)
        // Tests still marked running never finished: stopped by the user, or the runner died.
        results.finishUnfinished(as: outcome == .cancelled ? .cancelled : .error)
        resultsChanged = true
    }
}

/// Latest known status of every test across runs (what the Test Explorer shows).
public struct TestStatusBoard: Sendable, Equatable {
    public private(set) var statuses: [String: TestStatus] = [:]
    public private(set) var outcomes: [String: [TestOutcome]] = [:]

    public init() {}

    public var isEmpty: Bool { statuses.isEmpty }
    public subscript(id: String) -> TestStatus { statuses[id] ?? .notRun }

    /// Tests about to run show "queued" until the runner reports them.
    public mutating func markQueued(_ ids: [String]) {
        for id in ids { statuses[id] = .queued }
    }

    /// Applies (live or final) results. When the run is over, tests still queued or running
    /// were not executed by it (filtered out, or the run stopped early) and lose that state.
    public mutating func merge(_ results: RunResults, runIsOver: Bool) {
        let byTest = results.statusByTest
        for (id, status) in byTest { statuses[id] = status }
        outcomes.merge(Dictionary(grouping: results.outcomes, by: \.testId)) { _, new in new }
        if runIsOver {
            for (id, status) in statuses where status == .queued || status == .running {
                statuses[id] = byTest[id] ?? .notRun
            }
        }
    }

    /// Own status for a test; for a group, running/queued if any is, else the worst result.
    public func status(of tests: [DiscoveredTest]) -> TestStatus {
        Self.aggregate(tests.map { self[$0.id] })
    }

    /// Running/queued if any is, else the worst result, else not run.
    public static func aggregate(_ all: [TestStatus]) -> TestStatus {
        if all.contains(.running) { return .running }
        if all.contains(.queued) { return .queued }
        let finished = all.filter { $0 != .notRun }
        guard !finished.isEmpty else { return .notRun }
        return finished.reduce(.passed, RunResults.worst)
    }

    public func failed(in tests: [DiscoveredTest]) -> [DiscoveredTest] {
        tests.filter { self[$0.id].isFailure }
    }
}

extension RunScope {
    /// Ids of the catalog tests this scope selects.
    public func testIDs(in catalog: TestCatalog?) -> [String] {
        let all = catalog?.suites.flatMap(\.tests) ?? []
        switch self {
        case .all: return all.map(\.id)
        case .suite(let name): return catalog?.suites.first { $0.name == name }?.tests.map(\.id) ?? []
        case .path(let path): return all.filter { $0.file == path || $0.file.hasPrefix(path + "/") }.map(\.id)
        case .group(let name): return all.filter { $0.groups.contains(name) }.map(\.id)
        case .tests(let tests): return tests.map(\.id)
        }
    }
}
