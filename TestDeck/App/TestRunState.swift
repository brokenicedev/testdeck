import DeckGit
import Foundation
import Observation
import TestDeckKit

/// A run as the UI sees it: a thin main-actor wrapper around `RunOutputCollector`
/// (TestDeckKit, unit tested), drained every 100 ms so the UI stays fluid with large output.
/// Raw output stays complete in `Runs/<id>/`; the console keeps the last lines.
@MainActor
@Observable
final class TestRunState: Identifiable {
    typealias Status = RunOutputCollector.Status

    struct Line: Identifiable, Equatable {
        let id: Int
        let stream: RunOutputCollector.Stream
        let text: String
    }

    static let displayLimit = 3000

    let id: UUID
    let scope: RunScope
    /// Scope title, or the configuration's name.
    let title: String
    let configuration: RunConfiguration?
    /// Every test of the project runs (Run All, or a configuration step on all tests): a full run.
    let coversAllTests: Bool
    let collectsCoverage: Bool
    private(set) var coverage: CoverageReport?
    /// Why a run that asked for coverage produced none (shown outside the console too).
    var coverageProblem: String?
    let profileName: String
    let commandLine: String
    let outputDirectory: URL
    let startedAt = Date()
    /// Tests the scope selects (for progress).
    let plannedCount: Int
    /// Project root as the test process sees it (container path for Docker profiles).
    let processRoot: String
    private(set) var finishedAt: Date?
    private(set) var duration: Duration?
    private(set) var status: Status = .queued(position: 0)
    private(set) var lines: [Line] = []
    private(set) var totalLines = 0
    private(set) var results: RunResults
    var git: GitSnapshot?
    /// Called on the main actor when results change; `runIsOver` on the last call.
    @ObservationIgnored var onResults: ((RunResults, _ runIsOver: Bool) -> Void)?

    @ObservationIgnored let collector: RunOutputCollector
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var nextLineID = 0

    init(id: UUID, scope: RunScope, title: String, profileName: String, commandLine: String, outputDirectory: URL,
         matcher: ResultMatcher, plannedCount: Int, configuration: RunConfiguration? = nil, collectsCoverage: Bool = false, coversAllTests: Bool = false) {
        processRoot = matcher.projectPath
        self.collectsCoverage = collectsCoverage
        self.title = title
        self.configuration = configuration
        self.coversAllTests = coversAllTests
        self.id = id
        self.scope = scope
        self.profileName = profileName
        self.commandLine = commandLine
        self.outputDirectory = outputDirectory
        self.plannedCount = plannedCount
        results = RunResults(matcher: matcher)
        collector = RunOutputCollector(matcher: matcher, directory: outputDirectory)
        pump = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.drain()
            }
        }
    }

    var isActive: Bool { status.isActive }

    /// Tests reported so far (finished), for the progress bar.
    var reportedCount: Int { results.outcomes.filter { $0.status != .running && $0.status != .queued }.count }
    var expectedCount: Int { results.expectedCount ?? plannedCount }

    func appendInfo(_ text: String) {
        append(.info, [text])
    }

    func clearConsole() {
        lines.removeAll()
    }

    private func drain() {
        let batch = collector.take()
        if let report = batch.coverage { coverage = report }
        var finished = false
        for item in batch.items {
            switch item {
            case .lines(let stream, let text): append(stream, text)
            case .status(let s): status = s
            case .finished(let s, let d):
                status = s
                duration = d
                finishedAt = Date()
                finished = true
                pump?.cancel()
            }
        }
        if let newResults = batch.results {
            results = newResults
            onResults?(newResults, finished)
        } else if finished {
            onResults?(results, true)
        }
    }

    private func append(_ stream: RunOutputCollector.Stream, _ texts: [String]) {
        for text in texts {
            lines.append(Line(id: nextLineID, stream: stream, text: text))
            nextLineID += 1
            totalLines += 1
        }
        if lines.count > Self.displayLimit { lines.removeFirst(lines.count - Self.displayLimit) }
    }
}

extension RunOutputCollector.Status {
    var title: String {
        switch self {
        case .queued(let p): tr("Queued ({1})", "\(p)")
        case .running: tr("Running")
        case .passed: tr("Passed")
        case .failed: tr("Failed")
        case .runnerError(let c): tr("Runner error (exit {1})", "\(c)")
        case .cancelled: tr("Stopped")
        case .timedOut: tr("Timed out")
        case .couldNotRun: tr("Could not run")
        }
    }
}
