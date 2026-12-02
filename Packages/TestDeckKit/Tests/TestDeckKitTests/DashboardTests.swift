import Foundation
import Testing
@testable import TestDeckKit

@Suite struct DashboardTests {
    @Test func buildsKPIsFromHistoryAndStatuses() throws {
        let db = try AppDatabase.inMemory()
        let dir = try TempDir()
        let projectId = try #require(try ProjectStore(database: db).addProject(at: dir.folder("app")).id)
        let history = HistoryStore(database: db)
        func o(_ id: String, _ s: TestStatus, _ ms: Double) -> TestOutcome {
            TestOutcome(testId: id, isDiscovered: true, name: id, dataset: nil, className: nil, file: "t.php", line: 1, status: s,
                        durationMs: ms, assertions: 1, message: nil, details: nil, expected: nil, actual: nil, failureType: nil)
        }
        func save(_ id: String, _ t: TimeInterval, _ scope: RunScope, _ outcomes: [TestOutcome], ms: Double) throws {
            try history.save(RunRecord(id: id, projectId: projectId, profileId: nil, profileName: "L", scope: scope, status: .passed,
                                       startedAt: Date(timeIntervalSince1970: t), finishedAt: nil, durationMs: ms, command: "x",
                                       outcomes: outcomes), outcomes: outcomes)
        }
        try save("1", 100, .all, [o("t.php::a", .passed, 10), o("t.php::b", .failed, 300), o("t.php::c", .skipped, 1)], ms: 2000)
        try save("2", 200, .all, [o("t.php::a", .passed, 12), o("t.php::b", .failed, 280), o("t.php::c", .passed, 2)], ms: 4000)
        try save("3", 300, .suite("Unit"), [o("t.php::b", .passed, 250)], ms: 500)

        let tests = ["a", "b", "c", "d"].map { DiscoveredTest(name: $0, style: .pestFunction, file: "t.php", line: 1) }
        let catalog = TestCatalog(runner: .pest, suites: [.init(name: "Unit", roots: [], tests: tests, files: ["t.php"])], unreadableFiles: [])
        var board = TestStatusBoard()
        board.restore(try history.latestOutcomes(projectId: projectId))
        let failing = try history.mostFailing(projectId: projectId)
        let d = ProjectDashboard.build(catalog: catalog, board: board, runs: try history.runs(projectId: projectId),
                                       mostFailing: failing, coverage: 0.42, coverageThreshold: 0.8, regressions: 0)

        #expect(d.discoveredTests == 4)
        #expect((d.passed, d.failed, d.skipped, d.notRun) == (3, 0, 0, 1))
        #expect(d.successRate == 1)
        #expect(d.lastRun?.id == "3")
        #expect(d.lastFullRun?.id == "2")            // the partial run is not the last full run
        #expect(d.averageFullRunMs == 3000)
        #expect(d.runCount == 3)
        #expect(d.timeline.map(\.isFullRun) == [true, true, false])
        #expect(d.slowest.first?.testId == "t.php::b")
        #expect(failing.map(\.testId) == ["t.php::b"])
        #expect(failing.first?.failures == 2 && failing.first?.runs == 3)
        #expect(d.perSuite.map(\.count) == [4])
    }

    @Test func cypressTestsCountInTheTotals() {
        let php = [DiscoveredTest(name: "a", style: .phpunitMethod, file: "A.php", line: 1),
                   DiscoveredTest(name: "b", style: .pestFunction, file: "B.php", line: 1)]
        let catalog = TestCatalog(runner: .pest, suites: [.init(name: "Unit", roots: [], tests: php, files: ["A.php", "B.php"])], unreadableFiles: [])
        let e2e = ["home", "login", "users"].map { DiscoveredTest(name: $0, style: .cypress, file: "cypress/e2e/x.cy.js", line: 1) }
        let statuses: [String: TestStatus] = [e2e[0].id: .passed, e2e[1].id: .failed]
        let d = ProjectDashboard.build(catalog: catalog, board: TestStatusBoard(), runs: [], mostFailing: [], coverage: nil,
                                       coverageThreshold: nil, regressions: nil,
                                       e2eTests: e2e, e2eStatus: { statuses[$0.id] ?? .notRun })
        #expect(d.discoveredTests == 5)
        #expect((d.passed, d.failed, d.notRun) == (1, 1, 3))
        #expect(d.successRate == 0.5)
        #expect(d.perFramework.map(\.name) == ["PHPUnit", "Pest", "Cypress"])
        #expect(d.perFramework.map(\.count) == [1, 1, 3])
        #expect(d.perSuite.map(\.count) == [2])      // suites stay PHP; the view adds E2E · Cypress
    }

    @Test func emptyProject() {
        let d = ProjectDashboard.build(catalog: nil, board: TestStatusBoard(), runs: [], mostFailing: [], coverage: nil,
                                       coverageThreshold: nil, regressions: nil)
        #expect(d.successRate == nil)
        #expect(d.lastFullRun == nil)
        #expect(d.averageFullRunMs == nil)
    }
}
