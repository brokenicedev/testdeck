import Foundation
import Testing
@testable import TestDeckKit

/// Running only some tests of a Cypress spec / Playwright file.
@Suite struct E2EOnlyTests {
    private func test(_ name: String, _ describe: [String] = ["math"], file: String = "cypress/e2e/math.cy.js", line: Int = 3,
                      style: DiscoveredTest.Style = .cypress) -> DiscoveredTest {
        DiscoveredTest(name: name, style: style, file: file, line: line, describePath: describe)
    }

    private func matches(_ pattern: String, _ title: String) throws -> Bool {
        try NSRegularExpression(pattern: pattern).firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
    }

    @Test func titlePatterns() throws {
        let plain = CypressOnly.pattern(for: test("adds (with tax)", ["cart", "totals"]))
        #expect(try matches(plain, "cart totals adds (with tax)"))
        #expect(try !matches(plain, "cart totals adds (with tax) twice"))
        let template = CypressOnly.pattern(for: test("doubles ${n} to ${n * 2}"))
        #expect(try matches(template, "math doubles 2 to 4"))
        #expect(try !matches(template, "math adds"))
        let env = CypressOnly.environment([test("adds"), test("adds")])
        #expect(env[CypressOnly.environmentKey] == #"["^math adds$"]"#)
    }

    @Test func selectionOfWholeFilesRunsThemWhole() {
        let a = test("a"), b = test("b"), c = test("c", file: "cypress/e2e/other.cy.js")
        #expect(CypressOnly.selection([a, b], in: [a, b, c]) == nil)
        #expect(CypressOnly.selection([a], in: [a, b, c]) == [a])
        #expect(CypressOnly.selection([a, b, c], in: [a, b, c]) == nil)
    }

    @Test func supportScriptAndArguments() throws {
        let script = CypressOnly.script(projectSupport: "/p/cypress/support/e2e.js")
        #expect(script.contains(#"import "\/p\/cypress\/support\/e2e.js""#) || script.contains(#"import "/p/cypress/support/e2e.js""#))
        #expect(script.contains("this.skip()"))
        #expect(!CypressOnly.script(projectSupport: nil).contains("import"))
        let args = CypressCommand.arguments(specs: ["a.cy.js"], reporter: "r", reportDirectory: "d", supportFile: "/run/testdeck-support.js")
        #expect(args.suffix(2) == ["--config", "supportFile=/run/testdeck-support.js"])

        let root = try TempDir()
        let project = root.url
        try FileManager.default.createDirectory(at: project.appendingPathComponent("cypress/support"), withIntermediateDirectories: true)
        try "".write(to: project.appendingPathComponent("cypress/support/e2e.ts"), atomically: true, encoding: .utf8)
        var config = CypressConfig.defaults(file: "cypress.config.js")
        #expect(CypressOnly.projectSupportFile(root: project, config: config) == project.appendingPathComponent("cypress/support/e2e.ts").path)
        config.supportFile = "missing.js"
        #expect(CypressOnly.projectSupportFile(root: project, config: config) == nil)
    }

    @Test func playwrightLocations() {
        let tests = [test("a", file: "tests/shop.spec.ts", line: 12, style: .playwright),
                     test("b", file: "tests/shop.spec.ts", line: 4, style: .playwright)]
        #expect(PlaywrightCommand.locations(tests) == ["tests/shop.spec.ts:12", "tests/shop.spec.ts:4"])
    }
}
