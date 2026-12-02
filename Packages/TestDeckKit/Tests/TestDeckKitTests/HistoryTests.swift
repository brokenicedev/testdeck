import Foundation
import GRDB
import Testing
@testable import TestDeckKit

@Suite struct HistoryStoreTests {
    let db: AppDatabase
    let history: HistoryStore
    let projects: ProjectStore
    let projectId: Int64
    let dir: TempDir

    init() throws {
        db = try AppDatabase.inMemory()
        history = HistoryStore(database: db)
        projects = ProjectStore(database: db)
        dir = try TempDir()
        projectId = try #require(try projects.addProject(at: dir.folder("app")).id)
    }

    private func outcome(_ id: String, _ status: TestStatus, dataset: String? = nil) -> TestOutcome {
        TestOutcome(testId: id, isDiscovered: true, name: id, dataset: dataset, className: nil, file: "t.php", line: 1, status: status,
                    durationMs: 5, assertions: 1, message: status.isFailure ? "boom" : nil, details: nil, expected: nil, actual: nil, failureType: nil)
    }

    @discardableResult
    private func save(_ outcomes: [TestOutcome], at seconds: TimeInterval, scope: RunScope = .all, branch: String = "main",
                      status: RunRecord.Status = .passed, keep: Int = 200) throws -> RunRecord {
        let run = RunRecord(id: UUID().uuidString, projectId: projectId, profileId: nil, profileName: "Sail", scope: scope,
                            status: status, startedAt: Date(timeIntervalSince1970: seconds), finishedAt: nil, durationMs: 1000,
                            command: "php vendor/bin/pest", gitBranch: branch, gitSha: "abcdef1234", gitDirty: false,
                            outcomes: outcomes, outputDirectory: "/tmp/runs/\(seconds)")
        try history.save(run, outcomes: outcomes, keepRuns: keep)
        return run
    }

    @Test func savesRunWithCountsAndResults() throws {
        let run = try save([outcome("a", .passed), outcome("b", .failed), outcome("c", .skipped), outcome("d", .error)], at: 100, status: .failed)
        let loaded = try #require(try history.runs(projectId: projectId).first)
        #expect(loaded.id == run.id)
        #expect((loaded.total, loaded.passed, loaded.failed, loaded.errored, loaded.skipped) == (4, 1, 1, 1, 1))
        #expect(loaded.isFullRun)
        #expect(loaded.scope == .all)
        #expect(loaded.shortSHA == "abcdef1")
        #expect(try history.outcomes(runId: run.id).map(\.status) == [.passed, .failed, .skipped, .error])
    }

    @Test func latestOutcomePerTestAndDataset() throws {
        try save([outcome("a", .failed), outcome("b", .passed), outcome("e", .failed, dataset: "one"), outcome("e", .passed, dataset: "two")], at: 100)
        try save([outcome("a", .passed)], at: 200, scope: .tests([]))   // partial run: only "a"
        let latest = Dictionary(uniqueKeysWithValues: try history.latestOutcomes(projectId: projectId).map { ($0.id, $0.status) })
        #expect(latest["a"] == .passed)
        #expect(latest["b"] == .passed)
        #expect(latest["e#one"] == .failed)
        #expect(latest["e#two"] == .passed)

        var board = TestStatusBoard()
        board.restore(try history.latestOutcomes(projectId: projectId))
        #expect(board["a"] == .passed)
        #expect(board["e"] == .failed)   // worst data set
        #expect(board.failed(in: [DiscoveredTest(name: "x", style: .pestFunction, file: "t.php", line: 1)]).isEmpty)
    }

    @Test func regressionsAreTestsThatPassedBefore() throws {
        try save([outcome("a", .passed), outcome("b", .failed)], at: 100)
        let run = try save([outcome("a", .failed), outcome("b", .failed), outcome("c", .failed)], at: 200, status: .failed)
        #expect(try history.regressions(runId: run.id).map(\.testId) == ["a"])   // b was already failing, c is new
    }

    @Test func retentionKeepsTheNewestRuns() throws {
        for i in 0..<5 { try save([outcome("a", .passed)], at: Double(i), keep: 3) }
        let runs = try history.runs(projectId: projectId)
        #expect(runs.map(\.startedAt.timeIntervalSince1970) == [4, 3, 2])
        let orphans = try db.reader.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM test_result WHERE runId NOT IN (SELECT id FROM test_run)") }
        #expect(orphans == 0)
    }

    @Test func filters() throws {
        try save([outcome("a", .passed)], at: 100, branch: "main")
        try save([outcome("a", .failed)], at: 200, branch: "feature/x", status: .failed)
        #expect(try history.runs(projectId: projectId, filter: HistoryFilter(branch: "feature/x")).count == 1)
        #expect(try history.runs(projectId: projectId, filter: HistoryFilter(statuses: [.failed])).count == 1)
        #expect(try history.runs(projectId: projectId, filter: HistoryFilter(since: Date(timeIntervalSince1970: 150))).count == 1)
        #expect(try history.runs(projectId: projectId, filter: HistoryFilter(text: "abcdef")).count == 2)
        #expect(try history.branches(projectId: projectId) == ["feature/x", "main"])
    }

    @Test func deleteAndCascade() throws {
        let a = try save([outcome("a", .passed)], at: 100)
        try save([outcome("a", .passed)], at: 200)
        #expect(try history.delete(runIds: [a.id]) == ["/tmp/runs/100.0"])
        #expect(try history.runs(projectId: projectId).count == 1)
        try projects.removeProject(projectId)
        let left = try db.reader.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM test_result") }
        #expect(left == 0)
    }

    @Test func statusMapping() {
        #expect(RunRecord.status(from: .failed(exitCode: 2)) == (.failed, nil, 2))
        #expect(RunRecord.status(from: .couldNotRun("no php")).detail == "no php")
    }
}
