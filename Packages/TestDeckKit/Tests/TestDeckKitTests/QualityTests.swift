import Foundation
import Testing
@testable import TestDeckKit

@Suite struct PintTests {
    private func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/output/pint-1.32/\(name)", withExtension: nil))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func parse(_ name: String, _ mode: PintReport.Mode = .check) throws -> PintReport {
        try PintCommand.parse(stdout: fixture("\(name).stdout"), stderr: fixture("\(name).stderr"), mode: mode)
    }

    @Test func arguments() {
        #expect(PintCommand.arguments(mode: .check) == ["--test", "-v", "--format=json", "--output-to-file=php://stderr", "--output-format=json"])
        #expect(PintCommand.arguments(mode: .fix, files: ["app/A.php"]) == ["-v", "--format=json", "--output-to-file=php://stderr", "--output-format=json", "app/A.php"])
        #expect(PintCommand.arguments(mode: .check, dirty: true).prefix(2) == ["--test", "--dirty"])
    }

    @Test func checkWithIssuesHasRulesAndDiff() throws {
        let report = try parse("check")
        #expect(report.files.count == 1)
        let file = try #require(report.files.first)
        #expect(file.path == "app/Bad.php")
        #expect(file.fixers.contains("single_quote"))
        #expect(file.fixers.contains("no_unused_imports"))
        let diff = try #require(file.diff)
        #expect(diff.hasPrefix("@@ -1,10 +1,15 @@"))
        #expect(!diff.contains("/var/www/html"))
        #expect(report.errors.isEmpty)
        #expect(!report.isClean)
    }

    @Test func cleanProject() throws {
        let report = try parse("clean")
        #expect(report.isClean)
    }

    @Test func syntaxErrorsAreReported() throws {
        let report = try parse("parse-error")
        #expect(report.files.isEmpty)
        #expect(report.errors == [StyleError(path: "app/Broken.php", message: "Parse error: Unclosed '(' on line 2.")])
    }

    @Test func fixListsChangedFiles() throws {
        let report = try parse("fix", .fix)
        #expect(report.mode == .fix)
        #expect(report.files.map(\.path) == ["app/Bad.php"])
        #expect(report.files[0].diff != nil)
    }

    @Test func outputAroundTheJSONIsIgnored() throws {
        let stdout = "PHP Warning: something\n" + (try fixture("check.stdout")) + "\n"
        let stderr = "Deprecated: x\n" + (try fixture("check.stderr"))
        let report = try PintCommand.parse(stdout: stdout, stderr: stderr, mode: .check)
        #expect(report.files.first?.diff != nil)
    }

    @Test func noReportIsAnError() {
        #expect(throws: PintError.self) {
            try PintCommand.parse(stdout: "", stderr: "sh: vendor/bin/pint: not found", mode: .check)
        }
    }

    @Test func absolutePathsAreMadeRelative() throws {
        let stdout = #"{"tool":"pint","result":"fail","files":[{"path":"/var/www/html/app/X.php","fixers":["a"]}]}"#
        let report = try PintCommand.parse(stdout: stdout, stderr: "", mode: .check,
                                           paths: PathMapper(processRoot: "/var/www/html", localRoot: "/Users/me/p", links: []))
        #expect(report.files.map(\.path) == ["app/X.php"])
    }
}

@Suite struct UnifiedDiffTests {
    let diff = """
    @@ -1,4 +1,5 @@
     <?php
    +
     namespace App;
    -use A;
    -class X {
    +class X
    +{
    """

    @Test func linesHaveNumbers() {
        let lines = UnifiedDiff.lines(diff)
        #expect(lines.map(\.kind) == [.hunk, .context, .added, .context, .removed, .removed, .added, .added])
        #expect(lines[1].oldLine == 1 && lines[1].newLine == 1)
        #expect(lines[2].newLine == 2 && lines[2].oldLine == nil)
        #expect(lines[4].oldLine == 3)
        #expect(lines[6].newLine == 4)
    }

    @Test func firstChangedLineAndStats() {
        #expect(UnifiedDiff.firstChangedLine(diff) == 3)
        #expect(UnifiedDiff.firstChangedLine("@@ -1,2 +1,3 @@\n a\n+b\n c") == 2)
        #expect(UnifiedDiff.stats(diff) == (3, 2))
    }
}

@Suite struct QualityStoreTests {
    @Test func savesAndKeepsTheLatest() throws {
        let db = try AppDatabase.inMemory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = try ProjectStore(database: db).addProject(at: dir)
        var store = QualityStore(database: db)
        store.keep = 2
        let report = PintReport(mode: .check, files: [StyleIssue(path: "a.php", fixers: ["x"], diff: "@@ -1 +1 @@")], errors: [])
        for i in 0..<3 {
            try store.save(QualityRun(projectId: project.id!, mode: .check, startedAt: Date(timeIntervalSince1970: Double(i)),
                                      durationMs: 10, status: .issues, profileName: "Local", report: report))
        }
        let runs = try store.runs(projectId: project.id!)
        #expect(runs.count == 2)
        #expect(runs.first?.startedAt == Date(timeIntervalSince1970: 2))
        #expect(runs.first?.issueCount == 1)
        #expect(runs.first?.report == report)
    }
}
