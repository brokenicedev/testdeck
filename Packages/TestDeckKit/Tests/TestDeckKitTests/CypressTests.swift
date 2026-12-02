import Foundation
import Testing
@testable import TestDeckKit

@Suite struct CypressConfigTests {
    private var root: URL {
        Bundle.module.url(forResource: "Fixtures/projects/cypress-app", withExtension: nil)!
    }

    @Test func readsTheE2EBlockWithoutRunningIt() throws {
        let config = try #require(CypressConfig.load(root: root))
        #expect(config.file == "cypress.config.js")
        #expect(config.specPatterns == ["packages/shop/tests/cypress/integration/**/*.cy.{js,jsx,ts,tsx}"])
        #expect(config.baseUrl == "http://127.0.0.1:8001")
        #expect(config.supportFile == "packages/shop/tests/cypress/support/index.js")
        #expect(config.screenshotsFolder == "tests/cypress/screenshots")
        #expect(config.videosFolder == "tests/cypress/videos")
        #expect(config.video == false)
        #expect(config.retries == 1)
    }

    @Test func defaultsAndLegacyJSON() {
        let empty = CypressConfig.parse("module.exports = defineConfig({ e2e: { setupNodeEvents() {} } })", file: "cypress.config.js")
        #expect(empty.specPatterns == [CypressConfig.defaultSpecPattern])
        #expect(empty.baseUrl == nil)
        let json = CypressConfig.parse(#"{ "baseUrl": "http://localhost", "video": true, "specPattern": ["a/*.cy.js", "b/*.cy.js"] }"#, file: "cypress.json")
        #expect(json.baseUrl == "http://localhost")
        #expect(json.video)
        #expect(json.specPatterns == ["a/*.cy.js", "b/*.cy.js"])
    }

    @Test func computedValuesAreReportedNotGuessed() {
        let c = CypressConfig.parse("module.exports = defineConfig({ e2e: { baseUrl: process.env.APP_URL } })", file: "cypress.config.js")
        #expect(c.baseUrl == nil)
        #expect(c.unreadableKeys == ["baseUrl"])
    }
}

@Suite struct GlobTests {
    @Test func matchesLikeMinimatch() {
        let g = Glob("cypress/e2e/**/*.cy.{js,ts}")
        #expect(g.matches("cypress/e2e/a.cy.js"))
        #expect(g.matches("cypress/e2e/x/y/a.cy.ts"))
        #expect(!g.matches("cypress/e2e/a.cy.jsx"))
        #expect(!g.matches("cypress/e2e/a.js"))
        #expect(g.base == "cypress/e2e")
        #expect(Glob("*.hot-update.js").matches("main.hot-update.js"))
        #expect(Glob("specs/a.cy.js").base == "specs")
    }
}

@Suite struct CypressSpecParserTests {
    @Test func findsTestsWithTheirDescribes() throws {
        let url = Bundle.module.url(forResource: "Fixtures/projects/cypress-app/packages/shop/tests/cypress/integration/orders.cy.js", withExtension: nil)!
        let tests = CypressSpecParser.parse(try String(contentsOf: url, encoding: .utf8), file: "orders.cy.js")
        #expect(tests.map(\.title) == ["User can see index", "can open the order", "can delete the order", #"User can create a new "order""#])
        #expect(tests[1].describePath == ["Orders", "with an order"])
        #expect(tests[1].fullTitle == "Orders with an order can open the order")
        #expect(tests[2].isSkipped)
        #expect(tests[3].describePath == ["Orders"])
        #expect(tests[0].line == 12)
        #expect(tests[0].id == "orders.cy.js::Orders > User can see index")
    }

    @Test func onlyAndPendingSuites() {
        let tests = CypressSpecParser.parse("""
        describe.only('Users', () => {
          it('lists users', () => {})
          xit('is pending', () => {})
        })
        xdescribe('Old', () => {
          specify('never runs', () => {})
        })
        """, file: "u.cy.ts")
        #expect(tests.map(\.title) == ["lists users", "is pending", "never runs"])
        #expect(tests[0].isOnly && !tests[0].isSkipped)
        #expect(tests[1].isSkipped)
        #expect(tests[2].isSkipped && tests[2].describePath == ["Old"])
    }
}

@Suite struct CypressCatalogTests {
    @Test func discoversSpecsAndDatabaseResets() throws {
        let root = Bundle.module.url(forResource: "Fixtures/projects/cypress-app", withExtension: nil)!
        let config = try #require(CypressConfig.load(root: root))
        let catalog = CypressCatalog.discover(root: root, config: config)
        #expect(catalog.specs.map(\.file) == [
            "packages/shop/tests/cypress/integration/admin/users.cy.ts",
            "packages/shop/tests/cypress/integration/orders.cy.js",
        ])
        #expect(catalog.testCount == 7)
        #expect(catalog.databaseResetFiles == [
            "packages/shop/tests/cypress/integration/orders.cy.js",
            "packages/shop/tests/cypress/support/index.js",
        ])
    }
}
