import Foundation
import Testing
@testable import TestDeckKit

/// Output recorded with PHPStan 2.3.7 on a scratch project (paths rewritten to /var/www/html).
@Suite struct PHPStanTests {
    private func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/output/phpstan-2.3/\(name)", withExtension: nil))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let mapper = PathMapper(processRoot: "/var/www/html", localRoot: "/Users/dev/app", links: [])

    @Test func arguments() {
        #expect(PHPStanCommand.arguments() == ["analyse", "--error-format=json", "--no-progress", "--no-interaction", "--memory-limit=2G"])
        #expect(PHPStanCommand.arguments(files: ["app/A.php"]).last == "app/A.php")
    }

    @Test func errorsByFileWithLinesAndIdentifiers() throws {
        let report = try PHPStanCommand.parse(stdout: fixture("errors.json"), stderr: "", paths: mapper)
        #expect(report.issues.count == 5)
        #expect(report.files == ["app/Models/User.php", "app/Services/Billing.php"])
        let first = try #require(report.issues.first)
        #expect(first.path == "app/Models/User.php" && first.line == 11)
        #expect(first.identifier == "property.notFound")
        #expect(first.tip?.hasPrefix("Learn more") == true)
        #expect(report.issues.map(\.line) == [11, 16, 11, 12, 12])
        #expect(report.generalErrors.isEmpty && !report.isClean)
    }

    @Test func syntaxErrorIsNotIgnorable() throws {
        let report = try PHPStanCommand.parse(stdout: fixture("syntax-error.json"), stderr: "", paths: mapper)
        #expect(report.issues.map(\.identifier) == ["phpstan.parse"])
        #expect(report.issues.first?.ignorable == false)
    }

    @Test func unmatchedIgnorePatternPointsAtTheConfig() throws {
        let report = try PHPStanCommand.parse(stdout: fixture("unmatched-ignore.json"), stderr: "", paths: mapper)
        #expect(report.files.contains("phpstan-unmatched.neon"))
        #expect(report.issues.contains { $0.identifier == "ignore.unmatched" })
    }

    @Test func cleanRun() throws {
        let report = try PHPStanCommand.parse(stdout: #"{"totals":{"errors":0,"file_errors":0},"files":{},"errors":[]}"#, stderr: "")
        #expect(report.isClean)
    }

    @Test func noJSONExplainsWhy() throws {
        // PHPStan separates the keys with "›" and a non-breaking space.
        let bad = try fixture("bad-config.stderr")
        #expect(throws: PHPStanError.noReport(bad.trimmingCharacters(in: .whitespacesAndNewlines))) {
            try PHPStanCommand.parse(stdout: "", stderr: bad)
        }
        #expect(bad.hasPrefix("Invalid configuration:\nUnexpected item 'parameters"))
        #expect(throws: PHPStanError.noReport("Path /var/www/html/missing does not exist")) {
            try PHPStanCommand.parse(stdout: "", stderr: fixture("missing-path.stderr"))
        }
    }

    @Test func comparisonIgnoresMovedLinesAndCountsDuplicates() {
        let a = StaticIssue(path: "a.php", line: 10, message: "X", identifier: "x")
        let b = StaticIssue(path: "a.php", line: 20, message: "Y", identifier: "y")
        let previous = PHPStanReport(issues: [a, b, b])
        var moved = a
        moved.line = 14
        let c = StaticIssue(path: "b.php", line: 3, message: "Z", identifier: "z")
        let current = PHPStanReport(issues: [moved, b, c]).compared(with: previous, at: Date(timeIntervalSince1970: 0))
        #expect(current.issues.map(\.isNew) == [false, false, true])
        #expect(current.comparison?.newCount == 1)
        #expect(current.comparison?.fixed.map(\.message) == ["Y"])
    }

    @Test func configLevelPathsAndBaseline() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phpstan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        includes:
            - ./vendor/larastan/larastan/extension.neon
            - phpstan-baseline.neon

        parameters:
        \tlevel: 6
        \tpaths:
        \t\t- app
        \t\t- 'routes'
        """.write(to: dir.appendingPathComponent("phpstan.neon"), atomically: true, encoding: .utf8)
        try fixture("phpstan-baseline.neon").write(to: dir.appendingPathComponent("phpstan-baseline.neon"), atomically: true, encoding: .utf8)
        let config = try #require(PHPStanConfig.read(root: dir))
        #expect(config.file == "phpstan.neon")
        #expect(config.level == "6")
        #expect(config.paths == ["app", "routes"])
        #expect(config.baselines == ["phpstan-baseline.neon"])
        #expect(config.baselineErrors == 5)
        #expect(PHPStanConfig.read(root: dir.appendingPathComponent("none")) == nil)
    }

    @Test func storedWithTheRun() throws {
        let db = try AppDatabase.inMemory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phpstan-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pid = try #require(try ProjectStore(database: db).addProject(at: dir).id)
        let store = QualityStore(database: db)
        let report = PHPStanReport(issues: [StaticIssue(path: "a.php", line: 1, message: "X")], config: nil)
        try store.save(QualityRun(projectId: pid, tool: "phpstan", mode: .check, startedAt: Date(timeIntervalSince1970: 1), durationMs: 5,
                                  status: .issues, profileName: nil, report: nil, analysis: report))
        try store.save(QualityRun(projectId: pid, tool: "phpstan", mode: .check, startedAt: Date(timeIntervalSince1970: 2), durationMs: 5,
                                  status: .failed, profileName: nil, report: nil))
        let latest = try #require(try store.latestComplete(projectId: pid, tool: "phpstan"))
        #expect(latest.analysis == report && latest.issueCount == 1)
        #expect(try store.latestComplete(projectId: pid, tool: "pint") == nil)
    }
}
