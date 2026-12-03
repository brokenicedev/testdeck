import Foundation
import Testing
@testable import TestDeckKit

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/output/cypress-13.17/\(name)", withExtension: nil))
    return try Data(contentsOf: url)
}

/// The specs of the scratch project the fixtures were recorded from.
private let homeSpec = """
describe('Home', () => {
  beforeEach(() => cy.visit('index.html'))
  it('shows the title', () => {})
  context('button', () => {
    it('updates the text', () => {})
    it('fails on purpose', () => {})
  })
  it.skip('is skipped', () => {})
})
"""

private func catalog() -> CypressCatalog {
    let file = "cypress/e2e/home.cy.js", users = "cypress/e2e/admin/users.cy.js"
    return CypressCatalog(config: .defaults(file: "cypress.config.js"),
                          specs: [.init(file: users, tests: CypressSpecParser.parse("describe('Users', () => { it('passes', () => {}) })", file: users)),
                                  .init(file: file, tests: CypressSpecParser.parse(homeSpec, file: file))],
                          databaseResetFiles: [])
}

@Suite struct CypressCommandTests {
    @Test func headlessWithTestDeckReporter() {
        #expect(CypressCommand.arguments(specs: nil, reporter: "/tmp/run/testdeck-reporter.js", reportDirectory: "/tmp/r") == [
            "run", "--reporter", "/tmp/run/testdeck-reporter.js", "--reporter-options", "output=/tmp/r"])
        #expect(CypressCommand.arguments(specs: ["a.cy.js", "b.cy.js"], reporter: "r.js", reportDirectory: "/r").suffix(2) == ["--spec", "a.cy.js,b.cy.js"])
    }

    @Test func progressLines() throws {
        let stdout = String(decoding: try fixture("run.stdout"), as: UTF8.self)
        let progress = stdout.split(separator: "\n").compactMap { CypressProgress.parse(line: String($0)) }
        #expect(progress == [CypressProgress(spec: "home.cy.js", index: 1, total: 2),
                             CypressProgress(spec: "admin/users.cy.js", index: 2, total: 2)])
    }
}

/// Lines and files as Cypress 13.17 printed and wrote them with TestDeck's reporter.
@Suite struct CypressReporterTests {
    let failedLine = #"##testdeck {"event":"test","file":"cypress/e2e/home.cy.js","fullTitle":"Home button fails on purpose","state":"failed","durationMs":4012,"error":{"message":"Timed out retrying after 4000ms: expected '<p#o>' to have text 'something else'\nmore","stack":"AssertionError: Timed out\n    at Context.eval (webpack://e2e-cypress/./cypress/e2e/home.cy.js:15:19)"}}"#

    @Test func liveEventsMatchTheDiscoveredTests() throws {
        let event = try #require(CypressReporter.event(line: Substring(failedLine)))
        #expect(event.event == .test && event.state == "failed")
        #expect(CypressReporter.event(line: "  Running:  home.cy.js   (1 of 2)") == nil)
        let result = try #require(CypressReporter.result(of: event))
        let outcome = try #require(CypressResults.outcomes([result], catalog: catalog()).first)
        #expect(outcome.id == "cypress/e2e/home.cy.js::Home > button > fails on purpose")
        #expect(outcome.status == .failed && outcome.durationMs == 4012)
        #expect(outcome.message == "Timed out retrying after 4000ms: expected '<p#o>' to have text 'something else'")
        #expect(outcome.details?.contains("home.cy.js:15:19") == true)
        #expect(CypressReporter.consoleLine(event)?.hasPrefix("  ✗ Home button fails on purpose (4012 ms)") == true)
    }

    @Test func resultsFileWithAHookFailure() throws {
        let json = #"{"file":"cypress/e2e/hooks/broken.cy.js","tests":[{"fullTitle":"Broken setup never runs A","state":"failed","error":{"message":"\"before all\" hook failed: seed failed"}},{"fullTitle":"Broken setup never runs B","state":"skipped","error":{"message":"Not run: \"before all\" hook failed"}},{"fullTitle":"After still runs","state":"passed","durationMs":6}]}"#
        let spec = try #require(CypressReporter.parse(Data(json.utf8)))
        #expect(spec.file == "cypress/e2e/hooks/broken.cy.js")
        #expect(spec.cases.map(\.status) == [.failed, .pending, .passed])
        #expect(spec.cases[1].message == "Not run: \"before all\" hook failed")
    }

    @Test func installWritesTheScript() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cy-rep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try CypressReporter.install(in: dir)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("module.exports = TestDeckReporter"))
        #expect(text.contains("'##testdeck '"))
        #expect(!text.contains("\\\\n"))
    }
}

@Suite struct CypressJUnitTests {
    @Test func readsSpecFileAndCases() throws {
        let home = try #require(CypressJUnit.parse(try fixture("home.xml")))
        #expect(home.file == "cypress/e2e/home.cy.js")
        #expect(home.cases.map(\.fullTitle) == ["Home shows the title", "Home is skipped", "Home button updates the text", "Home button fails on purpose"])
        #expect(home.cases.map(\.status) == [.passed, .pending, .passed, .failed])
        let failed = home.cases[3]
        #expect(failed.message?.hasPrefix("Timed out retrying after 4000ms") == true)
        #expect(failed.details?.contains("home.cy.js:15:19") == true)
        #expect(home.cases[0].durationMs == 50)
    }

    @Test func matchesDiscoveredTestsAndScreenshots() throws {
        let specs = [try #require(CypressJUnit.parse(try fixture("home.xml"))), try #require(CypressJUnit.parse(try fixture("users.xml")))]
        let shots = ["cypress/screenshots/home.cy.js/Home -- button -- fails on purpose (failed).png",
                     "cypress/screenshots/home.cy.js/Home -- shows the title.png"]
        let outcomes = CypressResults.outcomes(specs, catalog: catalog(), screenshots: shots)
        #expect(outcomes.count == 5)
        let failed = try #require(outcomes.first { $0.status == .failed })
        #expect(failed.id == "cypress/e2e/home.cy.js::Home > button > fails on purpose")
        #expect(failed.screenshots == [shots[0]])
        #expect(outcomes.first { $0.fullTitle == "Users passes" }?.id == "cypress/e2e/admin/users.cy.js::Users > passes")
        #expect(outcomes.allSatisfy { $0.status == .failed || $0.screenshots.isEmpty })
    }

    @Test func unknownTestsKeepTheirTitle() throws {
        let specs = [try #require(CypressJUnit.parse(try fixture("users.xml")))]
        let empty = CypressCatalog(config: .defaults(file: "cypress.config.js"), specs: [], databaseResetFiles: [])
        #expect(CypressResults.outcomes(specs, catalog: empty).map(\.id) == ["cypress/e2e/admin/users.cy.js::Users passes"])
    }
}

@Suite struct CypressEnvironmentTests {
    private func project(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cy-env-\(UUID().uuidString)")
        for (name, text) in files {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return dir
    }

    private func resetting(support: String = "support.js") -> CypressCatalog {
        var config = CypressConfig.defaults(file: "cypress.config.js")
        config.supportFile = support
        return CypressCatalog(config: config, specs: [], databaseResetFiles: ["a.cy.js"])
    }

    @Test func states() throws {
        let wired = "before(() => cy.task('activateCypressEnvFile'))"
        let isolated = try project([".env": "DB_DATABASE=app\n", ".env.cypress": "DB_DATABASE=app_cypress\n", "support.js": wired])
        defer { try? FileManager.default.removeItem(at: isolated) }
        #expect(CypressEnvironmentCheck.inspect(root: isolated, catalog: resetting()).state == .isolated(database: "app_cypress"))

        let same = try project([".env": "DB_DATABASE=app\n", ".env.cypress": "DB_DATABASE=app\n", "support.js": wired])
        defer { try? FileManager.default.removeItem(at: same) }
        #expect(CypressEnvironmentCheck.inspect(root: same, catalog: resetting()).state == .sameDatabase("app"))

        let unwired = try project([".env": "DB_DATABASE=app\n", ".env.cypress": "DB_DATABASE=other\n", "support.js": "before(() => {})"])
        defer { try? FileManager.default.removeItem(at: unwired) }
        #expect(CypressEnvironmentCheck.inspect(root: unwired, catalog: resetting()).state == .swapNotWired)

        let missing = try project([".env": "DB_DATABASE=app\n"])
        defer { try? FileManager.default.removeItem(at: missing) }
        #expect(CypressEnvironmentCheck.inspect(root: missing, catalog: resetting()).state == .missingEnvFile)

        let noReset = CypressCatalog(config: .defaults(file: "c.js"), specs: [], databaseResetFiles: [])
        #expect(CypressEnvironmentCheck.inspect(root: missing, catalog: noReset).isSafe)
    }

    @Test func restoresAfterAnInterruptedRun() throws {
        // Swapped: .env is the Cypress one, .env.backup the development one.
        let dir = try project([".env": "DB_DATABASE=app_cypress\n", ".env.backup": "DB_DATABASE=app\n",
                               "support.js": "cy.task('activateCypressEnvFile')"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let check = CypressEnvironmentCheck.inspect(root: dir, catalog: resetting())
        #expect(check.isSwapped)
        #expect(check.state == .isolated(database: "app_cypress"))
        #expect(try CypressEnvironmentCheck.restoreIfSwapped(root: dir))
        #expect(try String(contentsOf: dir.appendingPathComponent(".env"), encoding: .utf8) == "DB_DATABASE=app\n")
        #expect(try String(contentsOf: dir.appendingPathComponent(".env.cypress"), encoding: .utf8) == "DB_DATABASE=app_cypress\n")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".env.backup").path))
        #expect(try !CypressEnvironmentCheck.restoreIfSwapped(root: dir))
    }
}

@Suite struct E2EStoreTests {
    @Test func latestOutcomePerTest() throws {
        let db = try AppDatabase.inMemory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = try ProjectStore(database: db).addProject(at: dir)
        let store = E2EStore(database: db)
        let pid = try #require(project.id)
        try store.save(E2ERun(projectId: pid, scopeTitle: "All specs", specs: nil, startedAt: Date(timeIntervalSince1970: 1),
                              durationMs: 10, status: .failed, command: "cypress run",
                              outcomes: [CypressOutcome(id: "a", file: "a.cy.js", fullTitle: "A", status: .failed),
                                         CypressOutcome(id: "b", file: "b.cy.js", fullTitle: "B", status: .passed)]))
        try store.save(E2ERun(projectId: pid, scopeTitle: "a.cy.js", specs: ["a.cy.js"], startedAt: Date(timeIntervalSince1970: 2),
                              durationMs: 5, status: .passed, command: "cypress run --spec a.cy.js",
                              outcomes: [CypressOutcome(id: "a", file: "a.cy.js", fullTitle: "A", status: .passed)]))
        let latest = try store.latestOutcomes(projectId: pid)
        #expect(latest["a"]?.status == .passed)
        #expect(latest["b"]?.status == .passed)
        #expect(try store.runs(projectId: pid).map(\.scopeTitle) == ["a.cy.js", "All specs"])
        #expect(try store.runs(projectId: pid).first?.passed == 1)
    }
}

@Suite struct CypressTreeTests {
    @Test func cypressSuiteInTheExplorerTree() throws {
        let root = try #require(TestTreeBuilder.buildCypress(catalog()))
        #expect(root.id == TestTreeBuilder.cypressSuiteID && root.isE2E)
        #expect(root.testCount == 5)
        // Common folder cypress/e2e: "admin" folder + home.cy.js
        #expect(root.children?.map(\.name) == ["admin", "home.cy.js"])
        let home = try #require(root.children?.last)
        #expect(home.kind == .file && home.file == "cypress/e2e/home.cy.js")
        let describe = try #require(home.children?.first)
        #expect(describe.kind == .describe && describe.name == "Home")
        let ids = home.tests.map(\.id)
        #expect(ids.contains("cypress/e2e/home.cy.js::Home > button > fails on purpose"))
        #expect(home.tests.first { $0.name == "is skipped" }?.isSkippedInSource == true)
    }

    @Test func commonFolder() {
        #expect(TestTreeBuilder.commonFolder(["a/b/c.js", "a/b/d/e.js"]) == "a/b")
        #expect(TestTreeBuilder.commonFolder(["x.js"]) == "")
    }
}
