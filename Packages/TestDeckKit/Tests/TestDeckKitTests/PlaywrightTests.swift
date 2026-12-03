import Foundation
import Testing
@testable import TestDeckKit

/// Fixtures recorded with Playwright 1.65 and TestDeck's reporter on a scratch project.
@Suite struct PlaywrightTests {
    private func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/output/playwright-1.65/\(name)", withExtension: nil))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func specs() throws -> [CypressCatalog.Spec] {
        [.init(file: "tests/admin/math.test.js", tests: CypressSpecParser.parse(try fixture("math.test.js.txt"), file: "tests/admin/math.test.js", dialect: .playwright)),
         .init(file: "tests/shop.spec.js", tests: CypressSpecParser.parse(try fixture("shop.spec.js.txt"), file: "tests/shop.spec.js", dialect: .playwright))]
    }

    @Test func parsesPlaywrightTests() throws {
        let shop = CypressSpecParser.parse(try fixture("shop.spec.js.txt"), file: "s.js", dialect: .playwright)
        #expect(shop.map(\.fullTitle) == ["shop shows the title", "shop adds to the cart", "shop checkout", "shop pays with card",
                                          "shop navigation opens about"])
        #expect(shop[2].isSkipped && shop[3].isSkipped && shop[3].isTodo)   // skip, fixme
        // test.step inside a test is not a test; test.fail() has no title.
        let math = CypressSpecParser.parse(try fixture("math.test.js.txt"), file: "m.js", dialect: .playwright)
        #expect(math.map(\.title) == ["double ${n}", "expected to fail"])
        #expect(math[0].isEach)
        let more = CypressSpecParser.parse("""
        test.describe.configure({ mode: 'serial' })
        test.describe.serial('flow', () => {
          test.beforeEach(async () => {})
          test.use({ locale: 'it' })
          test.only('one', async () => {})
        })
        test.describe.skip('off', () => { test('two', async () => {}) })
        """, file: "x.js", dialect: .playwright)
        #expect(more.map(\.fullTitle) == ["flow one", "off two"])
        #expect(more[0].isOnly && more[1].isSkipped)
    }

    @Test func eventsAndOutcomes() throws {
        let events = try fixture("events.txt").split(separator: "\n").compactMap(PlaywrightReporter.event(line:))
        #expect(events.first?.event == .begin && events.first?.total == 8)
        #expect(events.last?.event == .end)
        let outcomes = PlaywrightReporter.outcomes(events, specs: try specs())
        let byTitle = Dictionary(outcomes.map { ($0.fullTitle, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byTitle["double ${n}"]?.status == .passed)                 // both loop rows
        #expect(byTitle["expected to fail"]?.status == .passed)            // test.fail()
        let cart = try #require(byTitle["shop adds to the cart"])
        #expect(cart.status == .failed && cart.message == "Error: expect(locator).toHaveText(expected) failed")
        #expect(cart.trace?.hasSuffix("shop-shop-adds-to-the-cart-chrome/trace.zip") == true)
        #expect(byTitle["shop checkout"]?.status == .pending)
        #expect(byTitle["shop navigation opens about"]?.id == "tests/shop.spec.js::shop > navigation > opens about")
        #expect(outcomes.count == 7)
        // The results file holds the same.
        let url = try #require(Bundle.module.url(forResource: "Fixtures/output/playwright-1.65/results.json", withExtension: nil))
        #expect(PlaywrightReporter.outcomes(PlaywrightReporter.load(url), specs: try specs()) == outcomes)
    }

    @Test func retriesAndProjects() {
        func e(_ status: String, retry: Int, project: String) -> PlaywrightReporter.Event {
            .init(event: .test, file: "a.spec.ts", line: 1, titles: ["t"], project: project, status: status, expectedStatus: "passed",
                  retry: retry, durationMs: 1, message: status == "passed" ? nil : "boom")
        }
        let spec = CypressCatalog.Spec(file: "a.spec.ts", tests: CypressSpecParser.parse("test('t', async () => {})", file: "a.spec.ts", dialect: .playwright))
        let flaky = PlaywrightReporter.outcomes([e("failed", retry: 0, project: "chromium"), e("passed", retry: 1, project: "chromium")], specs: [spec])
        #expect(flaky.count == 1 && flaky[0].status == .passed && flaky[0].message == "Flaky: passed on retry 1")
        let browsers = PlaywrightReporter.outcomes([e("passed", retry: 0, project: "chromium"), e("timedOut", retry: 0, project: "webkit")], specs: [spec])
        #expect(browsers.count == 1 && browsers[0].status == .failed && browsers[0].message == "[webkit] boom")
    }

    @Test func config() throws {
        let c = PlaywrightConfig.parse(try fixture("playwright.config.js.txt"), file: "playwright.config.js")
        #expect(c.testDir == "tests" && c.testMatch == PlaywrightConfig.defaultTestMatch && c.projects == ["chrome"])
        let ts = PlaywrightConfig.parse("""
        export default defineConfig({
          testDir: './e2e', testMatch: '**/*.e2e.ts', testIgnore: ['**/legacy/**'],
          use: { baseURL: 'http://localhost:8000' },
          projects: [{ name: 'chromium', use: devices['Desktop Chrome'] }, { name: 'webkit' }],
        })
        """, file: "playwright.config.ts")
        #expect(ts.testDir == "e2e" && ts.testMatch == ["**/*.e2e.ts"] && ts.testIgnore == ["**/legacy/**"])
        #expect(ts.baseURL == "http://localhost:8000" && ts.projects == ["chromium", "webkit"])
        #expect(ts.isTest("checkout/pay.e2e.ts") && !ts.isTest("legacy/old.e2e.ts") && !ts.isTest("a.spec.ts"))
        #expect(PlaywrightConfig.parse("module.exports = { testMatch: /.*\\.pw\\.js/ }", file: "p.js").unreadable == ["testMatch"])
        #expect(PlaywrightCommand.arguments(files: ["tests/a.spec.ts"], reporter: "/r.cjs") ==
                ["test", "--reporter=/r.cjs,line", "--trace=retain-on-failure", "tests/a.spec.ts"])
    }
}
