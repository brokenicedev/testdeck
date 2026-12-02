import DeckProcess
import Foundation
import Testing
@testable import TestDeckKit

private func fixtureFile(_ path: String) throws -> URL {
    try #require(Bundle.module.url(forResource: "Fixtures/output/\(path)", withExtension: nil))
}

/// Waits until the collector reports the end of the run, draining batches like the app does.
private func drainUntilFinished(_ collector: RunOutputCollector) async throws -> (RunOutputCollector.Status, RunResults?, [String]) {
    var results: RunResults?
    var lines: [String] = []
    for _ in 0..<200 {
        let batch = collector.take()
        if let r = batch.results { results = r }
        for item in batch.items {
            if case .lines(_, let l) = item { lines += l }
            if case .finished(let status, _) = item { return (status, results, lines) }
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    Issue.record("run did not finish")
    return (.cancelled, results, lines)
}

private func catalog(_ tests: [DiscoveredTest]) -> TestCatalog {
    TestCatalog(runner: .phpunit, suites: [.init(name: "Unit", roots: ["tests/Unit"], tests: tests, files: [])], unreadableFiles: [])
}

@Suite struct CollectorPipelineTests {
    /// A fake runner replays real PHPUnit 11.5 stderr through a real process and the engine.
    @Test func realProcessToStatusBoard() async throws {
        let stderr = try fixtureFile("phpunit-11.5/stderr.txt")
        let stdout = try fixtureFile("phpunit-11.5/stdout.txt")
        let spec = ProcessSpec(executable: "/bin/sh", arguments: ["-c", "cat \"$1\"; cat \"$2\" >&2; exit 2", "sh", stdout.path, stderr.path])
        let tests = ["test_skipped", "test_incomplete", "test_risky", "test_error", "test_arrays", "test_even"].map {
            DiscoveredTest(name: $0, style: .phpunitMethod, file: "tests/Unit/CasesTest.php", line: 1, className: "Tests\\Unit\\CasesTest")
        } + ["test_addition", "test_wrong_sum", "slow"].map {
            DiscoveredTest(name: $0, style: .phpunitMethod, file: "tests/Unit/MathTest.php", line: 1, className: "Tests\\Unit\\MathTest")
        }
        let cat = catalog(tests)
        let collector = RunOutputCollector(matcher: ResultMatcher(catalog: cat, projectPath: "/project"), directory: nil)
        var board = TestStatusBoard()
        board.markQueued(RunScope.all.testIDs(in: cat))
        #expect(board.status(of: tests) == .queued)

        let engine = ExecutionEngine()
        await engine.submit(RunJob(resourceKey: "p", steps: [.init(role: .main, spec: spec)]), handler: collector.handler)
        let (status, results, lines) = try await drainUntilFinished(collector)
        let r = try #require(results)
        board.merge(r, runIsOver: true)

        #expect(status == .failed(exitCode: 2))   // exit 2 with failing tests is a test failure, not a runner error
        #expect(!lines.contains { $0.hasPrefix("##teamcity") || $0.contains("<testcase") })  // console stays clean
        #expect(lines.contains { $0.contains("FAILURES!") || $0.contains("ERRORS!") })
        #expect(board[tests[2].id] == .risky)
        #expect(board[tests[3].id] == .error)
        #expect(board[tests[6].id] == .passed)
        #expect(board.status(of: tests) == .error)
        #expect(board.failed(in: tests).map(\.name) == ["test_error", "test_arrays", "test_even", "test_wrong_sum"])
    }

    /// PHPUnit reports real paths: tests in a symlinked vendor package (or mounted elsewhere in
    /// a container) arrive with a file outside the project. They must still match.
    @Test func testsBehindASymlinkMatchByClassAndMethod() throws {
        let test = DiscoveredTest(name: "recorder_is_idempotent", style: .phpunitMethod,
                                  file: "vendor/brokenice/pulse/tests/Unit/AccountingEventTest.php", line: 131,
                                  className: "Brokenice\\Pulse\\Tests\\Unit\\AccountingEventTest")
        var results = RunResults(matcher: ResultMatcher(catalog: catalog([test]), projectPath: "/var/www/html"))
        let hint = "php_qn:///var/www/nitrogen-packages/pulse/tests/Unit/AccountingEventTest.php::\\Brokenice\\Pulse\\Tests\\Unit\\AccountingEventTest::recorder_is_idempotent"
        for line in ["##teamcity[testStarted name='recorder_is_idempotent' locationHint='\(hint)' flowId='1']",
                     "##teamcity[testFinished name='recorder_is_idempotent' duration='3' flowId='1']"] {
            results.apply(try #require(TeamCityMessage(line: line)))
        }
        #expect(results.statusByTest[test.id] == .passed)
        #expect(results.outcomes.first?.isDiscovered == true)
        results.apply(junit: [JUnitCase(name: "recorder_is_idempotent", file: "/var/www/nitrogen-packages/pulse/tests/Unit/AccountingEventTest.php",
                                        line: 131, className: "Brokenice\\Pulse\\Tests\\Unit\\AccountingEventTest", assertions: 2, time: 0.01, result: .passed)])
        #expect(results.outcomes.count == 1)
        #expect(results.outcomes.first?.assertions == 2)
    }

    @Test func boardForgetsQueuedTestsTheRunDidNotExecute() {
        let a = DiscoveredTest(name: "a", style: .pestFunction, file: "t.php", line: 1)
        let b = DiscoveredTest(name: "b", style: .pestFunction, file: "t.php", line: 2)
        var board = TestStatusBoard()
        board.markQueued([a.id, b.id])
        var r = RunResults(matcher: ResultMatcher(catalog: catalog([a, b]), projectPath: "/p"))
        r.apply(junit: [JUnitCase(name: "a", file: "t.php::a", line: nil, className: nil, assertions: 1, time: 0.1, result: .passed)])
        board.merge(r, runIsOver: false)
        #expect(board[b.id] == .queued)
        board.merge(r, runIsOver: true)
        #expect(board[a.id] == .passed)
        #expect(board[b.id] == .notRun)
    }
}
