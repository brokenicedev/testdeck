import Foundation
import Testing
@testable import TestDeckKit

/// The scratch project the Vitest 5.1 / Jest 30.5 fixtures were recorded from.
private let mathTest = """
import { describe, it, test, expect } from 'vitest'

describe('math', () => {
  it('adds', () => { expect(add(1, 2)).toBe(3) })
  test('fails on purpose', () => { expect(add(1, 1)).toBe(3) })
  describe('division', () => {
    it('divides', () => { expect(div(6, 3)).toBe(2) })
    it.skip('is skipped', () => {})
    it.todo('handles zero')
  })
  test.each([[1, 1, 2], [2, 2, 4]])('add(%i, %i) = %i', (a, b, c) => { expect(add(a, b)).toBe(c) })
})
"""

@Suite struct JSUnitTests {
    private func fixture(_ path: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/output/\(path)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    private func catalog(_ framework: JSUnitFramework, extra: [CypressCatalog.Spec] = []) -> JSUnitCatalog {
        JSUnitCatalog(config: JSUnitConfig(framework: framework, configFile: nil, include: JSUnitConfig.defaults(framework), exclude: []),
                      specs: [.init(file: "tests/math.test.js", tests: CypressSpecParser.parse(mathTest, file: "tests/math.test.js", dialect: .jest))] + extra)
    }

    @Test func jestDialect() {
        let tests = CypressSpecParser.parse(mathTest, file: "t.js", dialect: .jest)
        #expect(tests.map(\.fullTitle) == ["math adds", "math fails on purpose", "math division divides", "math division is skipped",
                                           "math division handles zero", "math add(%i, %i) = %i"])
        #expect(tests[3].isSkipped && tests[4].isTodo && tests[4].isSkipped)
        #expect(tests[5].isEach && tests[5].line == 11)
        let more = CypressSpecParser.parse("""
        test.concurrent.skip('a', () => {})
        fit('b', () => {})
        it.skipIf(process.env.CI)('c', () => {})
        describe.each([1])('d %i', () => { test('e', () => {}) })
        """, file: "x.js", dialect: .jest)
        #expect(more.map(\.title) == ["a", "b", "c", "e"])
        #expect(more[0].isSkipped && more[1].isOnly && !more[2].isSkipped)
        // Mocha keeps its words only: `test` is not a Cypress test.
        #expect(CypressSpecParser.parse("test('x', () => {})", file: "x.cy.js").isEmpty)
    }

    @Test func vitestReport() throws {
        let report = try #require(JSUnitResults.parse(try fixture("vitest-5.1/results.json"), roots: ["/Users/dev/app"]))
        #expect(report.fileErrors.keys.sorted() == ["tests/broken.test.js"])
        #expect(report.fileErrors["tests/broken.test.js"]?.hasPrefix("Cannot find module '../src/missing.js'") == true)
        let outcomes = JSUnitResults.outcomes(report, catalog: catalog(.vitest))
        let byTitle = Dictionary(outcomes.map { ($0.fullTitle, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byTitle["math adds"]?.status == .passed)
        #expect(byTitle["math fails on purpose"]?.status == .failed)
        #expect(byTitle["math fails on purpose"]?.message == "AssertionError: expected 2 to be 3 // Object.is equality")
        #expect(byTitle["math division is skipped"]?.status == .pending)
        #expect(byTitle["math division handles zero"]?.status == .pending)
        // The two .each rows fold into the template test.
        let each = try #require(byTitle["math add(%i, %i) = %i"])
        #expect(each.status == .passed && each.id == "tests/math.test.js::math > add(%i, %i) = %i")
        // Not found statically: own id.
        #expect(byTitle["top level test"]?.id == "src/strings.spec.js::top level test")
        #expect(outcomes.contains { $0.file == "tests/broken.test.js" && $0.status == .failed })
    }

    @Test func jestReport() throws {
        let report = try #require(JSUnitResults.parse(try fixture("jest-30.5/results.json"), roots: ["/Users/dev/app"]))
        #expect(report.fileErrors["src/__tests__/broken.js"]?.contains("Cannot find module '../missing'") == true)
        let broken = CypressCatalog.Spec(file: "src/__tests__/broken.js",
                                         tests: CypressSpecParser.parse("test('never runs', () => {})", file: "src/__tests__/broken.js", dialect: .jest))
        let outcomes = JSUnitResults.outcomes(report, catalog: catalog(.jest, extra: [broken]))
        let failed = try #require(outcomes.first { $0.fullTitle == "math fails on purpose" })
        #expect(failed.status == .failed && failed.message?.hasPrefix("Error: expect(received).toBe(expected)") == true)
        #expect(outcomes.first { $0.fullTitle == "math division handles zero" }?.status == .pending)
        let never = try #require(outcomes.first { $0.id == "src/__tests__/broken.js::never runs" })
        #expect(never.status == .failed && never.message?.hasPrefix("The file could not run: Cannot find module '../missing'") == true)
    }

    @Test func eachRowFailureFailsTheTemplate() {
        let spec = CypressJUnit.SpecResult(file: "tests/math.test.js", cases: [
            .init(fullTitle: "math add(1, 1) = 2", status: .passed, durationMs: 1, message: nil, details: nil),
            .init(fullTitle: "math add(2, 2) = 5", status: .failed, durationMs: 2, message: "expected 4 to be 5", details: "stack")])
        let outcomes = JSUnitResults.outcomes(.init(specs: [spec], fileErrors: [:]), catalog: catalog(.vitest))
        #expect(outcomes.count == 1)
        #expect(outcomes[0].status == .failed && outcomes[0].durationMs == 3)
        #expect(outcomes[0].message == "math add(2, 2) = 5: expected 4 to be 5")
    }

    @Test func commandLines() {
        #expect(JSUnitCommand.arguments(.vitest, files: nil, resultsFile: "/r.json") ==
                ["run", "--reporter=default", "--reporter=json", "--outputFile.json=/r.json"])
        #expect(JSUnitCommand.arguments(.vitest, files: ["a.test.ts"], resultsFile: "/r.json", coverageDirectory: "/c").suffix(5) ==
                ["--coverage.enabled=true", "--coverage.reporter=clover", "--coverage.reportOnFailure=true", "--coverage.reportsDirectory=/c", "a.test.ts"])
        #expect(JSUnitCommand.arguments(.jest, files: ["a.test.js"], resultsFile: "/r.json") ==
                ["--json", "--outputFile=/r.json", "--runTestsByPath", "a.test.js"])
        #expect(JSUnitCommand.arguments(.jest, files: nil, resultsFile: "/r.json", coverageDirectory: "/c") ==
                ["--json", "--outputFile=/r.json", "--coverage", "--coverageReporters=clover", "--coverageDirectory=/c"])
    }

    @Test func configAndDiscovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jsunit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ path: String, _ text: String) throws {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("src/a.test.ts", "test('a', () => {})")
        try write("src/__tests__/b.js", "it('b', () => {})")
        try write("node_modules/x/c.test.js", "test('c', () => {})")
        try write("cypress/e2e/d.spec.js", "it('d', () => {})")
        try write("resources/js/e.spec.js", "it('e', () => {})")

        let jest = JSUnitCatalog.discover(root: dir, config: JSUnitConfig.load(root: dir, framework: .jest))
        #expect(jest.specs.map(\.file) == ["resources/js/e.spec.js", "src/__tests__/b.js", "src/a.test.ts"])
        #expect(jest.testCount == 3)

        try write("vitest.config.ts", """
        import { defineConfig } from 'vitest/config'
        export default defineConfig({ test: { include: ['resources/js/**/*.spec.js'], exclude: ['**/skip/**'] } })
        """)
        let config = JSUnitConfig.load(root: dir, framework: .vitest)
        #expect(config.configFile == "vitest.config.ts" && config.include == ["resources/js/**/*.spec.js"] && config.exclude == ["**/skip/**"])
        #expect(JSUnitCatalog.discover(root: dir, config: config).specs.map(\.file) == ["resources/js/e.spec.js"])

        try write("package.json", #"{"jest": {"testMatch": ["<rootDir>/src/**/*.test.ts"]}}"#)
        let fromPackage = JSUnitConfig.load(root: dir, framework: .jest)
        #expect(fromPackage.configFile == "package.json" && fromPackage.include == ["src/**/*.test.ts"])
    }

    @Test func istanbulCloverUsesThePathAttribute() throws {
        let xml = String(decoding: try fixture("jest-30.5/clover.xml"), as: UTF8.self)
        let report = try CoverageParser.parse(xml, processRoot: "/Users/dev/app")
        #expect(report.files.map(\.path) == ["src/math.js"])
        #expect(report.lineRate != nil)
    }

    @Test func finishedFileLines() {
        #expect(JSUnitProgress.finishedFile(line: " ✓ src/strings.spec.js (1 test) 1ms") == "src/strings.spec.js")
        #expect(JSUnitProgress.finishedFile(line: " ❯ tests/math.test.js (7 tests | 1 failed | 1 skipped | 1 todo) 5ms") == "tests/math.test.js")
        #expect(JSUnitProgress.finishedFile(line: "   ❯ math (7)") == nil)
        #expect(JSUnitProgress.finishedFile(line: "     ✓ adds 1ms") == nil)
        #expect(JSUnitProgress.finishedFile(line: "FAIL src/__tests__/broken.js") == "src/__tests__/broken.js")
        #expect(JSUnitProgress.finishedFile(line: "\u{1B}[1mPASS\u{1B}[22m tests/a.test.js (5 s)") == "tests/a.test.js")
    }

    @Test func eachTemplates() throws {
        func matches(_ template: String, _ title: String) -> Bool {
            guard let r = JSUnitResults.templateRegex(template) else { return false }
            return r.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        }
        #expect(matches("cart discount %i minus %i%% is %i", "cart discount 100 minus 10% is 90"))
        #expect(matches("adds $a and $b", "adds 1 and 2"))
        #expect(matches("user $user.name", "user Ada"))
        #expect(!matches("add(%i, %i)", "sub(1, 2)"))
        #expect(JSUnitResults.templateRegex("no placeholders") == nil)
    }

    @Test func eachRowsTheTemplateDoesNotExplain() {
        // Vitest 5 prints "%i minus %i%% is %i" as "100 minus 10% 90 is NaN".
        let source = """
        describe('cart', () => {
          it('sums', () => {})
          describe('discount', () => {
            test.each([[100, 10, 90]])('%i minus %i%% is %i', () => {})
            it('rounds', () => {})
          })
        })
        """
        let catalog = JSUnitCatalog(config: JSUnitConfig(framework: .vitest, configFile: nil, include: [], exclude: []),
                                    specs: [.init(file: "c.test.js", tests: CypressSpecParser.parse(source, file: "c.test.js", dialect: .jest))])
        let spec = CypressJUnit.SpecResult(file: "c.test.js", cases: [
            .init(fullTitle: "cart discount 100 minus 10% 90 is NaN", status: .passed, durationMs: 1, message: nil, details: nil),
            .init(fullTitle: "cart discount rounds", status: .passed, durationMs: 1, message: nil, details: nil),
            .init(fullTitle: "cart other title", status: .passed, durationMs: 1, message: nil, details: nil)])
        let outcomes = JSUnitResults.outcomes(.init(specs: [spec], fileErrors: [:]), catalog: catalog)
        #expect(outcomes.map(\.id) == ["c.test.js::cart > discount > %i minus %i%% is %i", "c.test.js::cart > discount > rounds",
                                        "c.test.js::cart other title"])
    }
}
