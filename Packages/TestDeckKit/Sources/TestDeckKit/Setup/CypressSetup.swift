import DeckLocalization
import Foundation

/// Text edits of package.json that keep its formatting.
public enum PackageJSONEditor {
    /// Adds the scripts not already declared, inside `"scripts"` (created before the final brace
    /// when missing). Nil when there is nothing to add or the file is not an object.
    public static func addScripts(_ text: String, _ scripts: [(name: String, command: String)]) -> String? {
        let chars = Array(text)
        guard let rootOpen = chars.firstIndex(of: "{"), let rootClose = matchingBrace(chars, from: rootOpen) else { return nil }
        let indent = text.split(separator: "\n").dropFirst().first?.prefix { $0 == " " || $0 == "\t" }.description ?? "  "
        let unit = indent.isEmpty ? "  " : indent

        if let key = topLevelKey("scripts", in: chars, rootOpen: rootOpen, rootClose: rootClose),
           let open = chars[key...].firstIndex(of: "{"), let close = matchingBrace(chars, from: open) {
            let body = String(chars[(open + 1)..<close])
            let missing = scripts.filter { !body.contains("\"\(escape($0.name))\"") }
            guard !missing.isEmpty else { return nil }
            let lastValue = chars[(open + 1)..<close].lastIndex { !$0.isWhitespace }
            let entries = missing.map { "\(unit)\(unit)\"\(escape($0.name))\": \"\(escape($0.command))\"" }.joined(separator: ",\n")
            let head = String(chars[..<(lastValue.map { $0 + 1 } ?? open + 1)])
            let comma = lastValue == nil ? "" : ","
            return head + comma + "\n" + entries + "\n" + unit + String(chars[close...])
        }

        guard !scripts.isEmpty else { return nil }
        let lastValue = chars[(rootOpen + 1)..<rootClose].lastIndex { !$0.isWhitespace }
        let entries = scripts.map { "\(unit)\(unit)\"\(escape($0.name))\": \"\(escape($0.command))\"" }.joined(separator: ",\n")
        let block = "\(lastValue == nil ? "" : ",")\n\(unit)\"scripts\": {\n\(entries)\n\(unit)}\n"
        return String(chars[..<(lastValue.map { $0 + 1 } ?? rootOpen + 1)]) + block + String(chars[rootClose...])
    }

    /// `"type": "module"`: config files must use `export default`.
    public static func isModule(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["type"] as? String == "module"
    }

    /// Index of the `"key"` string that is a direct member of the root object.
    static func topLevelKey(_ key: String, in chars: [Character], rootOpen: Int, rootClose: Int) -> Int? {
        var depth = 0, i = rootOpen + 1
        let quoted = Array("\"\(key)\"")
        while i < rootClose {
            let c = chars[i]
            if c == "\"" {
                if depth == 0, i + quoted.count <= chars.count, Array(chars[i..<(i + quoted.count)]) == quoted {
                    // A key, not a value: the next non-space character is ':'.
                    if let next = chars[(i + quoted.count)...].firstIndex(where: { !$0.isWhitespace }), chars[next] == ":" { return i }
                }
                i = endOfString(chars, from: i)
            } else if c == "{" || c == "[" {
                depth += 1
            } else if c == "}" || c == "]" {
                depth -= 1
            }
            i += 1
        }
        return nil
    }

    static func matchingBrace(_ chars: [Character], from open: Int) -> Int? {
        var depth = 0, i = open
        while i < chars.count {
            switch chars[i] {
            case "\"": i = endOfString(chars, from: i)
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return nil
    }

    /// Index of the closing quote of the string starting at `start`.
    static func endOfString(_ chars: [Character], from start: Int) -> Int {
        var i = start + 1
        while i < chars.count {
            if chars[i] == "\\" { i += 2; continue }
            if chars[i] == "\"" { return i }
            i += 1
        }
        return chars.count - 1
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Files and commands to add Cypress to a project.
public enum CypressScaffold {
    public static let configFile = "cypress.config.js"
    public static let supportFile = "cypress/support/e2e.js"
    public static let exampleSpec = "cypress/e2e/home.cy.js"
    public static let ignoredFolders = ["/cypress/screenshots", "/cypress/videos", "/cypress/downloads"]
    public static let scripts: [(name: String, command: String)] = [("cy:open", "cypress open --e2e"), ("cy:run", "cypress run")]

    /// Adds Cypress as a dev dependency with the project's package manager.
    public static func installCommand(_ manager: NodeInfo.PackageManager) -> [String] {
        switch manager {
        case .npm: ["npm", "install", "--save-dev", "cypress"]
        case .pnpm: ["pnpm", "add", "--save-dev", "cypress"]
        case .yarn: ["yarn", "add", "--dev", "cypress"]
        case .bun: ["bun", "add", "--dev", "cypress"]
        }
    }

    public static func installDependenciesCommand(_ manager: NodeInfo.PackageManager) -> [String] {
        [manager.rawValue, "install"]
    }

    public static func config(baseURL: String, module: Bool) -> String {
        let base = baseURL.trimmingCharacters(in: .whitespaces)
        let body = """
        defineConfig({
            e2e: {
        \(base.isEmpty ? "" : "        baseUrl: '\(base.replacingOccurrences(of: "'", with: "\\'"))',\n")        specPattern: 'cypress/e2e/**/*.cy.{js,jsx,ts,tsx}',
                supportFile: '\(supportFile)',
                video: false,
            },
        })
        """
        return module
            ? "import { defineConfig } from 'cypress'\n\nexport default \(body)\n"
            : "const { defineConfig } = require('cypress')\n\nmodule.exports = \(body)\n"
    }

    public static let support = """
    // Loaded before every spec file: put custom commands and global hooks here.
    // https://on.cypress.io/custom-commands

    """

    public static let example = """
    // Created by TestDeck's Configuration Wizard: a first E2E check. Safe to change or delete.
    describe('Home page', () => {
        it('responds', () => {
            cy.visit('/')
            cy.get('body').should('be.visible')
        })
    })

    """

    /// .gitignore with Cypress's output folders, nil when they are already there.
    public static func gitignore(_ text: String) -> String? {
        let lines = Set(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        let missing = ignoredFolders.filter { !lines.contains($0) && !lines.contains(String($0.dropFirst())) }
        guard !missing.isEmpty else { return nil }
        let head = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
        return head + missing.joined(separator: "\n") + "\n"
    }
}

extension SetupPlanner {
    /// Cypress steps for `options`, after the PHP ones. Reads files; never writes.
    static func cypressPlan(for report: DiscoveryReport, root: URL, options: SetupOptions) -> [SetupAction] {
        let manager = report.node?.packageManager ?? .npm
        func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        var actions: [SetupAction] = []

        if options.installNodeDependencies {
            actions.append(SetupAction(id: "node-install", title: tr("Install the JavaScript dependencies"),
                                       detail: tr("Cypress is in package.json but not in node_modules. This also downloads the Cypress app (once per version, in ~/Library/Caches/Cypress)."),
                                       kind: .command(CypressScaffold.installDependenciesCommand(manager))))
        }

        guard options.installCypress else { return actions }
        let packageJSON = read("package.json")
        if let packageJSON {
            if let updated = PackageJSONEditor.addScripts(packageJSON, CypressScaffold.scripts) {
                actions.append(SetupAction(id: "cypress-scripts", title: tr("Add the Cypress scripts"),
                                           detail: tr("`cy:open` opens the Cypress app, `cy:run` runs the specs headless (TestDeck runs them itself, these are for the terminal)."),
                                           kind: .writeFile(path: "package.json", before: packageJSON, after: updated)))
            }
        } else {
            let scripts = CypressScaffold.scripts.map { "    \"\($0.name)\": \"\($0.command)\"" }.joined(separator: ",\n")
            actions.append(SetupAction(id: "cypress-package", title: tr("Create package.json"),
                                       detail: tr("The project has no package.json: Cypress is installed as a dev dependency of a private one."),
                                       kind: .writeFile(path: "package.json", before: nil, after: "{\n  \"private\": true,\n  \"scripts\": {\n\(scripts)\n  }\n}\n")))
        }

        actions.append(SetupAction(id: "install-cypress", title: tr("Install Cypress"),
                                   detail: tr("With {1}, as a dev dependency. The first install downloads the Cypress app (a few hundred MB, once per version).", "\(manager.rawValue)"),
                                   kind: .command(CypressScaffold.installCommand(manager))))

        if !FrameworkKind.cypress.configFiles.contains(where: exists) {
            let module = packageJSON.map(PackageJSONEditor.isModule) ?? false
            actions.append(SetupAction(id: "cypress-config", title: tr("Create {1}", "\(CypressScaffold.configFile)"),
                                       detail: options.cypressBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
                                           ? tr("Specs in cypress/e2e. No baseUrl: specs must visit full addresses.")
                                           : tr("Specs in cypress/e2e, visiting the app at {1}. Videos off; screenshots of failures stay on.", "\(options.cypressBaseURL)"),
                                       kind: .writeFile(path: CypressScaffold.configFile, before: nil,
                                                        after: CypressScaffold.config(baseURL: options.cypressBaseURL, module: module))))
        }
        if !exists(CypressScaffold.supportFile) {
            actions.append(SetupAction(id: "cypress-support", title: tr("Create {1}", "\(CypressScaffold.supportFile)"),
                                       detail: tr("Cypress loads it before every spec."),
                                       kind: .writeFile(path: CypressScaffold.supportFile, before: nil, after: CypressScaffold.support)))
        }
        if options.cypressExampleSpec, !exists(CypressScaffold.exampleSpec) {
            actions.append(SetupAction(id: "cypress-example", title: tr("Add an example spec"),
                                       detail: tr("Opens the home page and checks that it loads. The app must be running at the baseUrl."),
                                       kind: .writeFile(path: CypressScaffold.exampleSpec, before: nil, after: CypressScaffold.example)))
        }
        if let ignore = read(".gitignore"), let updated = CypressScaffold.gitignore(ignore) {
            actions.append(SetupAction(id: "cypress-gitignore", title: tr("Ignore Cypress's output folders"),
                                       detail: tr("Screenshots, videos and downloads of the runs stay out of git."),
                                       kind: .writeFile(path: ".gitignore", before: ignore, after: updated)))
        }
        if options.laravelCypressHelpers, report.isLaravel {
            actions.append(SetupAction(id: "cypress-laravel", title: tr("Laravel helpers and a separate database (laracasts/cypress)"),
                                       detail: """
                                       Optional, to do yourself: the package adds cy.login, cy.create (factories), cy.refreshDatabase… and swaps .env with .env.cypress during the runs. \
                                       After the boilerplate, give .env.cypress its own DB_DATABASE (never the development one) and create that database. \
                                       TestDeck then shows which database the specs reset.
                                       """,
                                       kind: .manual("composer require laracasts/cypress --dev\nphp artisan cypress:boilerplate")))
        }
        return actions
    }
}
