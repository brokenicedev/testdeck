import Foundation
import GRDB

/// A test that failed in several runs.
public struct FailingTest: Sendable, Equatable, Identifiable, FetchableRecord, Decodable {
    public var testId: String
    public var name: String
    public var failures: Int
    public var runs: Int
    public var lastFailedAt: Date
    public var id: String { testId }
    /// Share of the runs that executed it in which it failed.
    public var failureRate: Double { runs > 0 ? Double(failures) / Double(runs) : 0 }
}

extension HistoryStore {
    /// Tests that failed most often (failed or error) across the stored runs.
    public func mostFailing(projectId: Int64, limit: Int = 10) throws -> [FailingTest] {
        try database.reader.read { db in
            try FailingTest.fetchAll(db, sql: """
                SELECT r.testId AS testId, MAX(r.name) AS name,
                       SUM(CASE WHEN r.status IN ('failed', 'error') THEN 1 ELSE 0 END) AS failures,
                       COUNT(DISTINCT r.runId) AS runs,
                       MAX(CASE WHEN r.status IN ('failed', 'error') THEN t.startedAt END) AS lastFailedAt
                FROM test_result r JOIN test_run t ON t.id = r.runId
                WHERE t.projectId = ?
                GROUP BY r.testId
                HAVING failures > 0
                ORDER BY failures DESC, lastFailedAt DESC
                LIMIT ?
                """, arguments: [projectId, limit])
        }
    }
}

/// Everything the project dashboard shows, computed from the history, the latest known
/// results and the discovered tests. Values that are not known stay nil (shown as "—").
public struct ProjectDashboard: Sendable, Equatable {
    public struct RunPoint: Sendable, Equatable, Identifiable {
        public var id: String
        public var date: Date
        public var passed: Int
        public var failed: Int
        public var skipped: Int
        public var durationMs: Double?
        public var isFullRun: Bool
    }

    public var discoveredTests: Int
    /// Latest known status of every discovered test.
    public var passed: Int
    public var failed: Int
    public var skipped: Int
    public var notRun: Int
    /// passed / (passed + failed) over the latest known results; nil when nothing ran.
    public var successRate: Double?
    public var lastRun: RunRecord?
    /// Most recent run of all tests (partial runs are not representative).
    public var lastFullRun: RunRecord?
    public var averageFullRunMs: Double?
    public var runCount: Int
    public var coverage: Double?
    public var coverageThreshold: Double?
    public var timeline: [RunPoint]
    public var slowest: [TestOutcome]
    public var mostFailing: [FailingTest]
    /// Discovered tests per suite.
    public var perSuite: [(name: String, count: Int)]
    /// Discovered tests per framework, in a fixed order, only those with tests:
    /// PHPUnit (test methods, also when Pest runs them), Pest (test()/it()), Cypress.
    public var perFramework: [(name: String, count: Int)] = []
    /// Regressions of the last full run compared with the run before it.
    public var regressions: Int?

    public static func == (a: Self, b: Self) -> Bool {
        a.discoveredTests == b.discoveredTests && a.passed == b.passed && a.failed == b.failed && a.timeline == b.timeline
            && a.lastRun?.id == b.lastRun?.id && a.coverage == b.coverage && a.mostFailing == b.mostFailing && a.regressions == b.regressions
    }

    /// `e2eTests` (Cypress) count in the totals and the status counts with `e2eStatus`; run
    /// history, durations and slowest tests stay PHP-only (E2E runs have their own history).
    public static func build(catalog: TestCatalog?, board: TestStatusBoard, runs: [RunRecord], mostFailing: [FailingTest],
                             coverage: Double?, coverageThreshold: Double?, regressions: Int?,
                             e2eTests: [DiscoveredTest] = [], e2eStatus: (DiscoveredTest) -> TestStatus = { _ in .notRun },
                             jsTests: [DiscoveredTest] = [], jsRunner: String = "Vitest",
                             jsStatus: (DiscoveredTest) -> TestStatus = { _ in .notRun }) -> ProjectDashboard {
        let phpTests = catalog?.suites.flatMap(\.tests) ?? []
        let tests = phpTests + jsTests + e2eTests
        let statuses = phpTests.map { board[$0.id] } + jsTests.map(jsStatus) + e2eTests.map(e2eStatus)
        let passed = statuses.filter { $0 == .passed }.count
        let failed = statuses.filter { $0.isFailure || $0 == .risky }.count
        let skipped = statuses.filter { $0 == .skipped || $0 == .incomplete }.count
        let ran = passed + failed
        let full = runs.filter(\.isFullRun)
        let durations = full.prefix(20).compactMap(\.durationMs)
        let outcomes = phpTests.flatMap { board.outcomes[$0.id] ?? [] }
        let frameworks: [(String, Int)] = [
            ("PHPUnit", phpTests.filter { $0.style == .phpunitMethod }.count),
            ("Pest", phpTests.filter { $0.style == .pestFunction }.count),
            (jsRunner, jsTests.count),
            ("Cypress", e2eTests.count),
        ].filter { $0.1 > 0 }
        var dashboard = ProjectDashboard(
            discoveredTests: tests.count, passed: passed, failed: failed, skipped: skipped,
            notRun: tests.count - passed - failed - skipped,
            successRate: ran > 0 ? Double(passed) / Double(ran) : nil,
            lastRun: runs.first, lastFullRun: full.first,
            averageFullRunMs: durations.isEmpty ? nil : durations.reduce(0, +) / Double(durations.count),
            runCount: runs.count, coverage: coverage, coverageThreshold: coverageThreshold,
            timeline: runs.prefix(30).reversed().map {
                RunPoint(id: $0.id, date: $0.startedAt, passed: $0.passed, failed: $0.failures, skipped: $0.skipped + $0.incomplete,
                         durationMs: $0.durationMs, isFullRun: $0.isFullRun)
            },
            slowest: Array(outcomes.filter { $0.durationMs != nil }.sorted { ($0.durationMs ?? 0) > ($1.durationMs ?? 0) }.prefix(10)),
            mostFailing: mostFailing,
            perSuite: (catalog?.suites ?? []).map { ($0.name, $0.tests.count) },
            regressions: regressions)
        dashboard.perFramework = frameworks
        return dashboard
    }
}
