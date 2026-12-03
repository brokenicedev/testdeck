import DeckLocalization
import Foundation

/// Text edits of phpunit.xml that keep the file's own formatting and comments.
public enum PHPUnitXMLEditor {
    /// Sets `<env name=… value=…/>` entries inside `<php>`: existing `<env>`/`<server>` lines for
    /// those names (also commented-out ones, as Laravel ships them) are replaced; `<php>` is
    /// created before `</phpunit>` if missing.
    public static func setEnvironment(_ xml: String, _ values: [(name: String, value: String)]) -> String {
        let names = Set(values.map(\.name))
        var lines = xml.components(separatedBy: "\n")
        lines.removeAll { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.contains("<env ") || t.contains("<server ") else { return false }
            return names.contains { t.contains("name=\"\($0)\"") }
        }
        let indent = lines.first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("<testsuites") }?.prefix { $0 == " " } ?? "    "
        let entries = values.map { "\(indent)\(indent)<env name=\"\($0.name)\" value=\"\(escape($0.value))\"/>" }
        if let php = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("<php>") }) {
            lines.insert(contentsOf: entries, at: php + 1)
        } else if let end = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("</phpunit>") }) {
            lines.insert(contentsOf: ["\(indent)<php>"] + entries + ["\(indent)</php>"], at: end)
        }
        return lines.joined(separator: "\n")
    }

    /// Adds `<source><include><directory>…</directory></include></source>` (PHPUnit 10+) when
    /// the file has none.
    public static func ensureSource(_ xml: String, directories: [String]) -> String {
        guard !xml.contains("<source"), !directories.isEmpty else { return xml }
        var lines = xml.components(separatedBy: "\n")
        let indent = lines.first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("<testsuites") }?.prefix { $0 == " " } ?? "    "
        let block = ["\(indent)<source>", "\(indent)\(indent)<include>"]
            + directories.map { "\(indent)\(indent)\(indent)<directory>\($0)</directory>" }
            + ["\(indent)\(indent)</include>", "\(indent)</source>"]
        let anchor = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("</testsuites>") }
            ?? lines.lastIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("</phpunit>") }.map { $0 - 1 }
        guard let anchor else { return xml }
        lines.insert(contentsOf: block, at: anchor + 1)
        return lines.joined(separator: "\n")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }
}

/// Text edit of composer.json that keeps its formatting.
public enum ComposerJSONEditor {
    /// Adds `"autoload-dev": {"psr-4": {"Tests\\": "tests/"}}` before the final brace; nil when
    /// the file already has an autoload-dev section (left to the user) or is not an object.
    public static func addTestsAutoload(_ text: String) -> String? {
        guard !text.contains("\"autoload-dev\""), let close = text.lastIndex(of: "}") else { return nil }
        let head = text[..<close]
        guard let lastValue = head.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let indent = text.split(separator: "\n").dropFirst().first?.prefix { $0 == " " }.description ?? "    "
        let needsComma = head[lastValue] != "{"
        let block = "\(needsComma ? "," : "")\n\(indent)\"autoload-dev\": {\n\(indent)\(indent)\"psr-4\": {\n\(indent)\(indent)\(indent)\"Tests\\\\\": \"tests/\"\n\(indent)\(indent)}\n\(indent)}\n"
        return String(head[...lastValue]) + block + String(text[close...])
    }
}

/// One change the wizard will make. Nothing is applied before the user confirms the plan.
public struct SetupAction: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// A command run in the project's environment (`composer …`, `vendor/bin/pest --init`).
        case command([String])
        /// Write a file (relative path). `before` is nil for a new file.
        case writeFile(path: String, before: String?, after: String)
        /// Something the user must do outside the project (shown with a command to copy).
        case manual(String)
    }

    public var id: String
    public var title: String
    public var detail: String
    public var kind: Kind
}

/// What the user can ask the wizard to do.
public struct SetupOptions: Sendable, Equatable {
    public enum Framework: String, Sendable, CaseIterable { case pest, phpunit }
    public enum Database: String, Sendable, CaseIterable { case keep, sqliteMemory, dedicated }

    public var installFramework: Framework?
    public var database: Database = .keep
    /// Name of the dedicated database (Database.dedicated).
    public var dedicatedName: String = ""
    public var addCoverageSource = false
    public var diagnosticTest = false

    /// Add Cypress (package, config, support file) to a project that does not declare it.
    public var installCypress = false
    public var cypressBaseURL = ""
    public var cypressExampleSpec = true
    /// Run the example spec once everything is applied.
    public var runCypressExample = true
    /// Show the laracasts/cypress steps (Laravel only).
    public var laravelCypressHelpers = false
    /// Cypress is declared but not in node_modules: install the project's JavaScript dependencies.
    public var installNodeDependencies = false

    public init() {}
}

/// What the wizard proposes for a project, and the plan for chosen options.
public enum SetupPlanner {
    /// Recommended options from the discovery report.
    public static func recommendations(for report: DiscoveryReport) -> SetupOptions {
        var o = SetupOptions()
        let hasRunner = report.framework(.pest) != nil || report.framework(.phpunit) != nil
        if !hasRunner, report.php != nil { o.installFramework = report.isLaravel ? .pest : .phpunit }
        if report.isLaravel, let db = report.testDatabase {
            let unsafe = db.sharesDevelopmentDatabase || db.database?.source == ".env"
            if unsafe {
                o.database = db.connection?.value == "sqlite" || db.connection == nil ? .sqliteMemory : .dedicated
            }
            o.dedicatedName = "\(db.development.database ?? db.database?.value ?? "app")_testing"
        }
        if let config = report.phpunit, config.sourceIncludes.isEmpty { o.addCoverageSource = true }
        o.diagnosticTest = report.php != nil
        if let cypress = report.framework(.cypress) {
            o.installNodeDependencies = !cypress.binaryPresent
        } else {
            o.cypressBaseURL = report.environment.appURL ?? (report.isLaravel ? "http://localhost:8000" : "http://localhost:3000")
        }
        o.laravelCypressHelpers = report.isLaravel
        return o
    }

    /// The actions for `options`, in the order they will run. Reads files; never writes.
    public static func plan(for report: DiscoveryReport, root: URL, options: SetupOptions) -> [SetupAction] {
        var actions: [SetupAction] = []
        let runner: FrameworkKind? = options.installFramework.map { $0 == .pest ? .pest : .phpunit }
            ?? (report.framework(.pest) != nil ? .pest : report.framework(.phpunit) != nil ? .phpunit : nil)

        // Pest's init (and most test bases) use Tests\TestCase: the project must autoload tests/.
        // Added before `composer require`, which then regenerates the autoloader.
        if options.installFramework != nil, let composerText = try? String(contentsOf: root.appendingPathComponent("composer.json"), encoding: .utf8),
           !composerText.contains("\"Tests\\\\\""), let updated = ComposerJSONEditor.addTestsAutoload(composerText) {
            actions.append(SetupAction(id: "autoload-tests", title: tr("Autoload the tests folder"),
                                       detail: tr("Maps the Tests\\ namespace to tests/ (autoload-dev), as Laravel projects already do: test base classes such as Tests\\TestCase need it."),
                                       kind: .writeFile(path: "composer.json", before: composerText, after: updated)))
        }

        switch options.installFramework {
        case .pest?:
            actions.append(SetupAction(id: "install-pest", title: tr("Install Pest"),
                                       detail: tr("Composer picks the Pest version that matches this project's PHP and PHPUnit."),
                                       kind: .command(["composer", "require", "pestphp/pest", "--dev", "--with-all-dependencies"])))
            actions.append(SetupAction(id: "init-pest", title: tr("Initialize Pest"),
                                       detail: tr("Creates tests/Pest.php (and phpunit.xml with example tests if they are missing)."),
                                       kind: .command(["vendor/bin/pest", "--init"])))
        case .phpunit?:
            actions.append(SetupAction(id: "install-phpunit", title: tr("Install PHPUnit"),
                                       detail: tr("Composer picks the PHPUnit version that matches this project's PHP."),
                                       kind: .command(["composer", "require", "--dev", "phpunit/phpunit"])))
            if report.phpunit == nil {
                actions.append(SetupAction(id: "init-phpunit", title: tr("Create phpunit.xml"),
                                           detail: tr("PHPUnit's own generator asks no questions with defaults."),
                                           kind: .command(["vendor/bin/phpunit", "--generate-configuration"])))
            }
        case nil:
            break
        }

        // phpunit.xml edits (only when the file exists now; after an install the user reruns the wizard).
        if let config = report.phpunit, let before = try? String(contentsOf: root.appendingPathComponent(config.file), encoding: .utf8) {
            var after = before
            switch options.database {
            case .sqliteMemory:
                after = PHPUnitXMLEditor.setEnvironment(after, [("DB_CONNECTION", "sqlite"), ("DB_DATABASE", ":memory:")])
            case .dedicated where !options.dedicatedName.isEmpty:
                after = PHPUnitXMLEditor.setEnvironment(after, [("DB_DATABASE", options.dedicatedName)])
            default:
                break
            }
            if options.addCoverageSource {
                after = PHPUnitXMLEditor.ensureSource(after, directories: [report.isLaravel ? "app" : "src"])
            }
            if after != before {
                actions.append(SetupAction(id: "phpunit-xml", title: tr("Update {1}", "\(config.file)"),
                                           detail: databaseDetail(options),
                                           kind: .writeFile(path: config.file, before: before, after: after)))
            }
            if options.database == .dedicated {
                actions.append(SetupAction(id: "create-db", title: tr("Create the database “{1}”", "\(options.dedicatedName)"),
                                           detail: tr("TestDeck does not create databases. Create it once with your database tool, then run the migrations for tests (RefreshDatabase does it automatically)."),
                                           kind: .manual("CREATE DATABASE \(options.dedicatedName);")))
            }
        }

        actions += cypressPlan(for: report, root: root, options: options)

        if options.diagnosticTest, let runner {
            let path = "tests/Unit/TestDeckDiagnosticTest.php"
            let exists = FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
            if !exists {
                actions.append(SetupAction(id: "diagnostic", title: tr("Add a diagnostic test"),
                                           detail: tr("A one-assertion test TestDeck runs to check the environment. Delete it whenever you like."),
                                           kind: .writeFile(path: path, before: nil, after: diagnosticTest(runner))))
            }
        }
        return actions
    }

    static func databaseDetail(_ o: SetupOptions) -> String {
        switch o.database {
        case .sqliteMemory: tr("Tests use SQLite in memory: fast, isolated, nothing to create. Migrations run in every test that uses RefreshDatabase.")
        case .dedicated: tr("Tests use the database “{1}” on the same server as development, never your development data.", "\(o.dedicatedName)")
        case .keep: tr("Adds the code folder to measure for code coverage.")
        }
    }

    public static func diagnosticTest(_ runner: FrameworkKind) -> String {
        if runner == .pest {
            return """
            <?php

            // Created by TestDeck's Configuration Wizard to check the test environment.
            // Safe to delete.

            test('the test environment works', function () {
                expect(PHP_VERSION)->not->toBeEmpty();
            });

            """
        }
        return """
        <?php

        namespace Tests\\Unit;

        use PHPUnit\\Framework\\TestCase;

        /**
         * Created by TestDeck's Configuration Wizard to check the test environment.
         * Safe to delete.
         */
        final class TestDeckDiagnosticTest extends TestCase
        {
            public function test_the_test_environment_works(): void
            {
                $this->assertNotEmpty(PHP_VERSION);
            }
        }

        """
    }

    /// Writes a file of the plan, keeping a copy of the previous content in `backupDirectory`.
    /// Refuses paths outside the project. Returns the backup URL, if any.
    @discardableResult
    public static func write(_ path: String, content: String, root: URL, backupDirectory: URL) throws -> URL? {
        // Lexical check (not standardizedFileURL: it rewrites /private/tmp → /tmp only for paths
        // that exist, so a root and a new file under it could compare differently).
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !path.hasPrefix("/"), !components.isEmpty, !components.contains(".."), !components.contains("~") else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path])
        }
        let target = root.appendingPathComponent(path)
        var backup: URL?
        if FileManager.default.fileExists(atPath: target.path) {
            let copy = backupDirectory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: target, to: copy)
            backup = copy
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: target, atomically: true, encoding: .utf8)
        return backup
    }
}
