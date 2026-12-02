import Foundation
import Testing
@testable import TestDeckKit

@Suite struct PackageJSONEditorTests {
    @Test func addsAScriptsSectionKeepingTheFile() throws {
        let text = "{\n  \"private\": true,\n  \"type\": \"module\"\n}\n"
        let out = try #require(PackageJSONEditor.addScripts(text, CypressScaffold.scripts))
        #expect(out == "{\n  \"private\": true,\n  \"type\": \"module\",\n  \"scripts\": {\n    \"cy:open\": \"cypress open --e2e\",\n    \"cy:run\": \"cypress run\"\n  }\n}\n")
        #expect(try JSONSerialization.jsonObject(with: Data(out.utf8)) is [String: Any])
    }

    @Test func addsOnlyMissingScriptsToTheExistingSection() throws {
        let text = "{\n    \"scripts\": {\n        \"dev\": \"vite\",\n        \"cy:run\": \"cypress run\"\n    },\n    \"devDependencies\": {\"scripts\": \"x\"}\n}"
        let out = try #require(PackageJSONEditor.addScripts(text, CypressScaffold.scripts))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        #expect(json["scripts"] as? [String: String] == ["dev": "vite", "cy:run": "cypress run", "cy:open": "cypress open --e2e"])
        #expect(out.contains("        \"cy:open\": \"cypress open --e2e\"\n    }"))
        #expect(PackageJSONEditor.addScripts(out, CypressScaffold.scripts) == nil)
    }

    @Test func emptyScriptsAndEmptyObject() throws {
        let a = try #require(PackageJSONEditor.addScripts("{\"scripts\": {}}", [("a", "b")]))
        #expect((try JSONSerialization.jsonObject(with: Data(a.utf8)) as? [String: Any])?["scripts"] as? [String: String] == ["a": "b"])
        let b = try #require(PackageJSONEditor.addScripts("{}", [("a", "b")]))
        #expect((try JSONSerialization.jsonObject(with: Data(b.utf8)) as? [String: Any])?["scripts"] as? [String: String] == ["a": "b"])
    }

    @Test func moduleType() {
        #expect(PackageJSONEditor.isModule("{\"type\": \"module\"}"))
        #expect(!PackageJSONEditor.isModule("{\"name\": \"x\"}"))
    }
}

@Suite struct CypressScaffoldTests {
    @Test func installCommands() {
        #expect(CypressScaffold.installCommand(.npm) == ["npm", "install", "--save-dev", "cypress"])
        #expect(CypressScaffold.installCommand(.pnpm) == ["pnpm", "add", "--save-dev", "cypress"])
        #expect(CypressScaffold.installDependenciesCommand(.yarn) == ["yarn", "install"])
    }

    @Test func configIsReadByTheParser() {
        for module in [true, false] {
            let text = CypressScaffold.config(baseURL: "http://app.test", module: module)
            #expect(text.contains(module ? "export default defineConfig" : "module.exports = defineConfig"))
            let config = CypressConfig.parse(text, file: CypressScaffold.configFile)
            #expect(config.baseUrl == "http://app.test")
            #expect(config.specPatterns == ["cypress/e2e/**/*.cy.{js,jsx,ts,tsx}"])
            #expect(config.supportFile == CypressScaffold.supportFile)
        }
        #expect(!CypressScaffold.config(baseURL: " ", module: true).contains("baseUrl"))
    }

    @Test func gitignore() {
        #expect(CypressScaffold.gitignore("/vendor") == "/vendor\n/cypress/screenshots\n/cypress/videos\n/cypress/downloads\n")
        #expect(CypressScaffold.gitignore("cypress/screenshots\n/cypress/videos\n/cypress/downloads\n") == nil)
    }
}

@Suite struct CypressSetupPlanTests {
    @Test func laravelProjectWithoutCypress() throws {
        let root = try fixture("laravel-pest")
        let report = ProjectScanner.scan(root)
        var o = SetupPlanner.recommendations(for: report)
        #expect(!o.installCypress && !o.installNodeDependencies)
        #expect(o.cypressBaseURL == "http://localhost:8000")
        o.diagnosticTest = false
        o.installCypress = true
        let plan = SetupPlanner.plan(for: report, root: root, options: o)
        #expect(plan.map(\.id) == ["cypress-scripts", "install-cypress", "cypress-config", "cypress-support", "cypress-example", "cypress-laravel"])
        #expect(plan[1].kind == .command(["npm", "install", "--save-dev", "cypress"]))
        guard case .writeFile(CypressScaffold.configFile, nil, let config) = plan[2].kind else { Issue.record(); return }
        #expect(config.hasPrefix("import { defineConfig }"))   // "type": "module"
        guard case .manual = plan[5].kind else { Issue.record(); return }
    }

    @Test func projectWithoutPackageJSON() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cy-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "node_modules\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let report = ProjectScanner.scan(root)
        var o = SetupPlanner.recommendations(for: report)
        o.installCypress = true
        o.cypressExampleSpec = false
        let plan = SetupPlanner.plan(for: report, root: root, options: o)
        #expect(plan.map(\.id) == ["cypress-package", "install-cypress", "cypress-config", "cypress-support", "cypress-gitignore"])
        guard case .writeFile("package.json", nil, let pkg) = plan[0].kind else { Issue.record(); return }
        let json = try #require(try JSONSerialization.jsonObject(with: Data(pkg.utf8)) as? [String: Any])
        #expect((json["scripts"] as? [String: String])?["cy:run"] == "cypress run")
        guard case .writeFile(_, nil, let config) = plan[2].kind else { Issue.record(); return }
        #expect(config.hasPrefix("const { defineConfig } = require('cypress')"))
    }

    @Test func declaredButNotInstalledOffersTheInstall() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cy-declared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "{\"devDependencies\": {\"cypress\": \"^13.0.0\"}}".write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: root.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        let report = ProjectScanner.scan(root)
        let o = SetupPlanner.recommendations(for: report)
        #expect(o.installNodeDependencies && !o.installCypress)
        let plan = SetupPlanner.plan(for: report, root: root, options: o)
        #expect(plan.map(\.kind) == [.command(["pnpm", "install"])])
    }
}
