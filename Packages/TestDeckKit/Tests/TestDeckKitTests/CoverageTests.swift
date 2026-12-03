import Foundation
import Testing
@testable import TestDeckKit

private func fixtureXML(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/output/phpunit-11.5/\(name)", withExtension: nil))
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite struct CoverageParserTests {
    @Test func realClover() throws {
        let r = try CoverageParser.parse(try fixtureXML("clover.xml"), processRoot: "/project")
        #expect(r.format == .clover)
        #expect(r.files.map(\.path) == ["src/Calculator.php", "src/Untested.php"])
        let calc = r.files[0]
        #expect((calc.linesTotal, calc.linesCovered) == (5, 3))
        #expect(calc.coveredLines == [6, 8, 11, 13, 16])
        #expect(calc.uncoveredLines == [14, 19, 21])
        #expect(calc.methodsTotal == 3 && calc.methodsCovered == 1)
        #expect(calc.branchesTotal == nil)          // PHPUnit reports no branch data: N/A, not 0%
        #expect(r.linesTotal == 6 && r.linesCovered == 3)
        #expect(r.lineRate == 0.5)
        #expect(r.branchRate == nil)
        #expect(r.uncoveredFiles.map(\.path) == ["src/Untested.php"])
        #expect(r.folders()["src"]! == (3, 6))
    }

    @Test func realCobertura() throws {
        let r = try CoverageParser.parse(try fixtureXML("cobertura.xml"), processRoot: "/project")
        #expect(r.format == .cobertura)
        #expect(r.files.map(\.path) == ["src/Calculator.php", "src/Untested.php"])
        #expect(r.files[0].coveredLines == [8, 13, 16])
        #expect(r.files[0].uncoveredLines == [14, 21])
        #expect(r.files[0].methodsTotal == nil)    // Cobertura from PHPUnit has no method totals we use
    }

    @Test func coberturaBranchesFromJSTools() throws {
        let xml = """
        <?xml version="1.0"?>
        <coverage line-rate="0.5" branch-rate="0.5" timestamp="1700000000000">
          <sources><source>/app</source></sources>
          <packages><package><classes>
            <class filename="src/a.js"><lines>
              <line number="1" hits="2" branch="true" condition-coverage="50% (1/2)"/>
              <line number="2" hits="0"/>
            </lines></class>
          </classes></package></packages>
        </coverage>
        """
        let r = try CoverageParser.parse(xml, processRoot: "/app")
        #expect(r.files.first?.path == "src/a.js")
        #expect(r.branchesTotal == 2 && r.branchesCovered == 1)
        #expect(r.branchRate == 0.5)
    }

    @Test func mergeAndRegressions() throws {
        let base = try CoverageParser.parse(try fixtureXML("clover.xml"), processRoot: "/project")
        var other = base
        other.files[0].coveredLines = [14]
        other.files[0].uncoveredLines = [21]
        let merged = base.merged(with: other)
        #expect(merged.files[0].coveredLines.contains(14))
        #expect(merged.files[0].linesCovered == 4)

        var worse = base
        worse.files[0].linesCovered = 1
        let drops = worse.regressions(since: base)
        #expect(drops.map(\.file.path) == ["src/Calculator.php"])
        #expect(drops.first?.before == 0.6)
    }

    @Test func stderrCarriesJUnitThenCoverage() throws {
        var demux = StructuredStderr()
        let junit = "<?xml version=\"1.0\"?>\n<testsuites>\n</testsuites>"
        let clover = try fixtureXML("clover.xml")
        for line in (junit + "\n" + clover + "\nPHP Warning: after").components(separatedBy: "\n") {
            if case .plain(let l)? = demux.consume(line), !l.isEmpty { #expect(l == "PHP Warning: after") }
        }
        #expect(demux.takeJUnit().contains("<testsuites>"))
        let cov = demux.takeCoverage()
        #expect(try CoverageParser.parse(cov, processRoot: "/project").files.count == 2)
        #expect(demux.takeCoverage().isEmpty)
    }
}

@Suite struct CoverageStoreTests {
    @Test func saveLoadAndThreshold() throws {
        let db = try AppDatabase.inMemory()
        let dir = try TempDir()
        let projects = ProjectStore(database: db)
        let project = try projects.addProject(at: dir.folder("app"))
        let projectId = try #require(project.id)
        let run = RunRecord(id: "R1", projectId: projectId, profileId: nil, profileName: "L", scope: .all, status: .passed,
                            startedAt: Date(), finishedAt: nil, durationMs: nil, command: "x", outcomes: [])
        try HistoryStore(database: db).save(run, outcomes: [])
        let store = CoverageStore(database: db)
        let report = try CoverageParser.parse(try fixtureXML("clover.xml"), processRoot: "/project")
        let summary = try store.save(report, runId: "R1", projectId: projectId, driver: "xdebug")
        #expect(summary.lineRate == 0.5)
        #expect(summary.branchRate == nil)
        #expect(try store.report(for: summary).files == report.files)
        #expect(try store.summary(runId: "R1")?.driver == "xdebug")

        try projects.setCoverageThreshold(projectId, 0.8)
        #expect(try projects.library().project(id: projectId)?.coverageThreshold == 0.8)
        try projects.setCoverageThreshold(projectId, 7)   // clamped
        #expect(try projects.library().project(id: projectId)?.coverageThreshold == 1)

        try HistoryStore(database: db).delete(runIds: ["R1"])   // cascade
        #expect(try store.summaries(projectId: projectId).isEmpty)
    }

    @Test func javaScriptCoverageIsSeparateAndFollowsItsRun() throws {
        let db = try AppDatabase.inMemory()
        let dir = try TempDir()
        let project = try ProjectStore(database: db).addProject(at: dir.folder("app"))
        let projectId = try #require(project.id)
        let e2e = E2EStore(database: db)
        try e2e.save(E2ERun(id: "J1", projectId: projectId, framework: "vitest", scopeTitle: "All", specs: nil, startedAt: Date(),
                            durationMs: 10, status: .passed, command: "vitest run", outcomes: []))
        let store = CoverageStore(database: db)
        let report = try CoverageParser.parse(try fixtureXML("clover.xml"), processRoot: "/project")
        try store.save(report, runId: "J1", projectId: projectId, driver: "vitest", language: "js")
        #expect(try store.summaries(projectId: projectId).isEmpty)
        #expect(try store.summaries(projectId: projectId, language: "js").map(\.runId) == ["J1"])

        // Pruning the run removes its coverage (trigger instead of a foreign key).
        var keepNone = e2e
        keepNone.keep = 0
        try keepNone.save(E2ERun(id: "J2", projectId: projectId, framework: "vitest", scopeTitle: "All", specs: nil, startedAt: Date(),
                                 durationMs: 10, status: .passed, command: "vitest run", outcomes: []))
        #expect(try store.summaries(projectId: projectId, language: "js").isEmpty)
    }
}
