import Foundation
import GRDB
import Testing
@testable import TestDeckKit

/// A configuration that runs every test is a full run (Quality Gate, dashboard), like Run All.
@Suite struct FullRunTests {
    @Test func stepsThatRunEveryTest() {
        #expect(RunConfiguration.Step(scope: .all).runsEveryTest)
        #expect(RunConfiguration.Step(scope: .all, extraArguments: ["--stop-on-failure", "--order-by=random"]).runsEveryTest)
        #expect(!RunConfiguration.Step(scope: .all, extraArguments: ["--filter", "Cart"]).runsEveryTest)
        #expect(!RunConfiguration.Step(scope: .all, extraArguments: ["--group=slow"]).runsEveryTest)
        #expect(!RunConfiguration.Step(scope: .all, extraArguments: ["tests/Unit"]).runsEveryTest)
        #expect(!RunConfiguration.Step(scope: .suite("Unit")).runsEveryTest)
        #expect(!RunConfiguration.Step(kind: .pint).runsEveryTest)
    }

    @Test func recordsOfConfigurations() {
        func record(_ scope: RunScope, configuration: Int64?, covers: Bool?) -> RunRecord {
            RunRecord(id: "r", projectId: 1, profileId: nil, profileName: "PHP", scope: scope, status: .passed, startedAt: Date(),
                      finishedAt: nil, durationMs: nil, command: "php vendor/bin/phpunit", outcomes: [], configurationId: configuration,
                      coversAllTests: covers)
        }
        #expect(record(.all, configuration: nil, covers: nil).isFullRun)
        #expect(!record(.all, configuration: 3, covers: nil).isFullRun)   // older callers: unchanged
        #expect(record(.all, configuration: 3, covers: true).isFullRun)
        #expect(!record(.suite("Unit"), configuration: nil, covers: false).isFullRun)
    }

    @Test func migrationMarksPastConfigurationRuns() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v11_js_unit")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO project (id, name, path, createdAt) VALUES (1, 'App', '/tmp/app', CURRENT_TIMESTAMP)")
            func insert(_ id: String, scope: String, command: String, configuration: String) throws {
                try db.execute(sql: """
                    INSERT INTO test_run (id, projectId, profileName, scope, scopeTitle, isFullRun, status, startedAt, command,
                                          total, passed, failed, errored, skipped, incomplete, risky, configurationId)
                    VALUES (?, 1, 'PHP', ?, 'x', 0, 'passed', CURRENT_TIMESTAMP, ?, 1, 1, 0, 0, 0, 0, 0, \(configuration))
                    """, arguments: [id, scope, command])
            }
            let all = #"{"all":{}}"#
            try insert("full", scope: all, command: "php vendor/bin/phpunit --log-teamcity php://stderr", configuration: "7")
            try insert("filtered", scope: all, command: "php vendor/bin/phpunit --filter Cart --log-junit x", configuration: "7")
            try insert("grouped", scope: all, command: "php vendor/bin/phpunit --group=slow", configuration: "7")
            try insert("suite", scope: #"{"suite":{"_0":"Unit"}}"#, command: "php vendor/bin/phpunit --testsuite Unit", configuration: "7")
            try insert("twoSteps", scope: all, command: "php a\nphp b", configuration: "7")
            try insert("partial", scope: #"{"path":{"_0":"tests/Unit"}}"#, command: "php vendor/bin/phpunit tests/Unit", configuration: "NULL")
        }
        try AppDatabase.migrator.migrate(queue)
        let full = try queue.read { db in try String.fetchAll(db, sql: "SELECT id FROM test_run WHERE isFullRun = 1 ORDER BY id") }
        #expect(full == ["full"])
    }
}
