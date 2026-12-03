import Foundation
import Testing
@testable import TestDeckKit

@Suite struct QualityGateTests {
    private func tests(failures: Int = 0, status: RunRecord.Status = .passed, ms: Double = 30_000) -> QualityGateInputs.Tests {
        .init(status: status, failures: failures, total: 100, durationMs: ms, date: Date(timeIntervalSince1970: 0))
    }

    private func phpstan(_ status: QualityRun.Status, issues: Int, newCount: Int?) -> QualityRun {
        let list = (0..<issues).map { StaticIssue(path: "a.php", line: $0, message: "E\($0)") }
        var report = PHPStanReport(issues: list)
        if let newCount { report.comparison = .init(previousRunAt: Date(), newCount: newCount, fixed: []) }
        return QualityRun(projectId: 1, tool: "phpstan", mode: .check, startedAt: Date(), durationMs: 1, status: status,
                          profileName: nil, report: nil, analysis: report)
    }

    @Test func greenWhenEveryRulePasses() {
        var rules = QualityGateRules()
        rules.maxDurationSeconds = 60
        let pint = QualityRun(projectId: 1, mode: .check, startedAt: Date(), durationMs: 1, status: .clean, profileName: nil,
                              report: PintReport(mode: .check, files: [], errors: []))
        let result = QualityGate.evaluate(rules, QualityGateInputs(
            tests: tests(), coverage: 0.82, previousCoverage: 0.8205, coverageThreshold: 0.8,
            phpstan: .run(phpstan(.issues, issues: 3, newCount: 0)), pint: .run(pint), e2eFailures: 0, e2eHasResults: true))
        #expect(result.checks.map(\.kind) == [.tests, .coverage, .coverageTrend, .phpstan, .pint, .e2e, .duration])
        #expect(result.checks.allSatisfy { $0.status == .passed })
        #expect(result.status == .passed)
    }

    @Test func failuresAndMissingData() {
        var rules = QualityGateRules()
        rules.maxDurationSeconds = 10
        let result = QualityGate.evaluate(rules, QualityGateInputs(
            tests: tests(failures: 2, status: .failed), coverage: 0.70, previousCoverage: 0.75, coverageThreshold: 0.8,
            phpstan: .run(phpstan(.issues, issues: 4, newCount: 1)), pint: .notRun, e2eFailures: 0, e2eHasResults: false))
        func status(_ k: GateCheck.Kind) -> GateCheck.Status? { result.checks.first { $0.kind == k }?.status }
        #expect(status(.tests) == .failed)
        #expect(status(.coverage) == .failed)
        #expect(status(.coverageTrend) == .failed)
        #expect(status(.phpstan) == .failed)
        #expect(status(.pint) == .missing)
        #expect(status(.e2e) == .missing)
        #expect(status(.duration) == .failed)
        #expect(result.status == .failed)
        #expect(result.checks.first { $0.kind == .coverage }?.detail == "70%: 10% short")
    }

    @Test func toolsNotInstalledAndUnsetLimitsDoNotApply() {
        let result = QualityGate.evaluate(QualityGateRules(), QualityGateInputs(tests: tests()))
        #expect(result.checks.map(\.kind) == [.tests])
        #expect(result.status == .passed)
        #expect(QualityGate.evaluate(QualityGateRules(), QualityGateInputs()).status == .incomplete)
    }

    @Test func firstPHPStanAnalysisWithErrorsFails() {
        let result = QualityGate.evaluate(QualityGateRules(), QualityGateInputs(phpstan: .run(phpstan(.issues, issues: 2, newCount: nil))))
        let check = result.checks.first { $0.kind == .phpstan }
        #expect(check?.status == .failed)
        #expect(check?.detail.contains("baseline") == true)
    }

    @Test func disabledRulesAreSkipped() {
        var rules = QualityGateRules()
        rules.noFailingTests = false
        rules.coverageNotDropping = false
        let result = QualityGate.evaluate(rules, QualityGateInputs(tests: tests(failures: 5, status: .failed), coverage: 0.1, previousCoverage: 0.9))
        #expect(result.checks.isEmpty)
    }

    @Test func coverageOfFullRunsOnly() {
        func summary(_ run: String, _ rate: Double, _ t: Double) -> CoverageSummary {
            CoverageSummary(runId: run, projectId: 1, format: "clover", driver: nil, createdAt: Date(timeIntervalSince1970: t),
                            linesTotal: 1000, linesCovered: Int(rate * 1000), methodsTotal: nil, methodsCovered: nil,
                            branchesTotal: nil, branchesCovered: nil)
        }
        let list = [summary("partial", 0.10, 3), summary("full2", 0.80, 2), summary("full1", 0.78, 1)]
        let c = QualityGate.fullRunCoverage(list) { $0.hasPrefix("full") }
        #expect(c.latest == 0.80 && c.previous == 0.78)
    }

    @Test func rulesAndGateAreStored() throws {
        let db = try AppDatabase.inMemory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProjectStore(database: db)
        let id = try #require(try store.addProject(at: dir).id)
        var rules = QualityGateRules()
        rules.pintClean = false
        rules.maxDurationSeconds = 120
        try store.setGateRules(id, rules)
        #expect(try store.library().project(id: id)?.gateRules == rules)
        try store.setGateRules(id, .defaults)
        #expect(try store.library().project(id: id)?.gateRules == nil)

        let gate = QualityGate.evaluate(.defaults, QualityGateInputs(tests: tests()), at: Date(timeIntervalSince1970: 5))
        let run = RunRecord(id: "r1", projectId: id, profileId: nil, profileName: "Local", scope: .all, status: .passed,
                            startedAt: Date(timeIntervalSince1970: 1), finishedAt: nil, durationMs: 10, command: "phpunit",
                            outcomes: [], gate: gate)
        _ = try HistoryStore(database: db).save(run, outcomes: [])
        #expect(try HistoryStore(database: db).runs(projectId: id).first?.gate == gate)
    }

    @Test func javaScriptTestsRule() throws {
        var input = QualityGateInputs(tests: .init(status: .passed, failures: 0, total: 3, durationMs: 10, date: Date()))
        #expect(QualityGate.evaluate(.defaults, input).checks.allSatisfy { $0.kind != .jsUnit })   // no JS tests
        input.jsFailures = 0
        input.jsRunner = "Vitest"
        #expect(QualityGate.evaluate(.defaults, input).checks.first { $0.kind == .jsUnit }?.status == .missing)
        input.jsHasResults = true
        input.jsFailures = 2
        let check = try #require(QualityGate.evaluate(.defaults, input).checks.first { $0.kind == .jsUnit })
        #expect(check.status == .failed && check.detail == "2 Vitest tests failing in the latest results")

        // A JavaScript-only project: no PHP rules.
        var jsOnly = QualityGateInputs()
        jsOnly.hasPHPTests = false
        jsOnly.jsFailures = 0
        jsOnly.jsHasResults = true
        #expect(QualityGate.evaluate(.defaults, jsOnly).checks.map(\.kind) == [.jsUnit])
        #expect(QualityGate.evaluate(.defaults, jsOnly).status == .passed)

        // Rules stored before the JS rule existed decode with it on.
        let old = #"{"noFailingTests":false,"minimumCoverage":true,"coverageNotDropping":true,"coverageTolerance":0.001,"noNewPHPStanErrors":true,"pintClean":true,"noFailingE2E":true}"#
        let rules = try JSONDecoder().decode(QualityGateRules.self, from: Data(old.utf8))
        #expect(!rules.noFailingTests && rules.noFailingJSTests && rules.maxDurationSeconds == nil)
    }
}
