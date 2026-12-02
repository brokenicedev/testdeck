import Foundation
import Testing
@testable import TestDeckKit

/// Laravel 11's default phpunit.xml (DB lines commented out).
private let laravelXML = """
<?xml version="1.0" encoding="UTF-8"?>
<phpunit xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
         xsi:noNamespaceSchemaLocation="vendor/phpunit/phpunit/phpunit.xsd"
         bootstrap="vendor/autoload.php"
         colors="true"
>
    <testsuites>
        <testsuite name="Unit">
            <directory>tests/Unit</directory>
        </testsuite>
    </testsuites>
    <php>
        <env name="APP_ENV" value="testing"/>
        <env name="BCRYPT_ROUNDS" value="4"/>
        <!-- <env name="DB_CONNECTION" value="sqlite"/> -->
        <!-- <env name="DB_DATABASE" value=":memory:"/> -->
        <env name="MAIL_MAILER" value="array"/>
    </php>
</phpunit>
"""

@Suite struct PHPUnitXMLEditorTests {
    @Test func replacesCommentedDatabaseLinesAndKeepsTheRest() throws {
        let out = PHPUnitXMLEditor.setEnvironment(laravelXML, [("DB_CONNECTION", "sqlite"), ("DB_DATABASE", ":memory:")])
        #expect(!out.contains("<!-- <env name=\"DB_"))
        #expect(out.contains("        <env name=\"DB_CONNECTION\" value=\"sqlite\"/>"))
        #expect(out.contains("<env name=\"MAIL_MAILER\" value=\"array\"/>"))
        // Still valid and read back by TestDeck's own parser.
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("phpunit.xml")
        try out.write(to: file, atomically: true, encoding: .utf8)
        let config = try PHPUnitConfig.parse(file, relativeTo: dir.url)
        #expect(config.environmentValue("DB_DATABASE") == ":memory:")
        #expect(config.environmentValue("APP_ENV") == "testing")
    }

    @Test func createsPhpSectionAndSource() throws {
        let minimal = "<phpunit>\n    <testsuites>\n        <testsuite name=\"Unit\"><directory>tests</directory></testsuite>\n    </testsuites>\n</phpunit>\n"
        var out = PHPUnitXMLEditor.setEnvironment(minimal, [("DB_DATABASE", "shop_testing")])
        out = PHPUnitXMLEditor.ensureSource(out, directories: ["app"])
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("phpunit.xml")
        try out.write(to: file, atomically: true, encoding: .utf8)
        let config = try PHPUnitConfig.parse(file, relativeTo: dir.url)
        #expect(config.environmentValue("DB_DATABASE") == "shop_testing")
        #expect(config.sourceIncludes == ["app"])
        #expect(PHPUnitXMLEditor.ensureSource(out, directories: ["src"]) == out)   // idempotent
    }
}

@Suite struct SetupPlannerTests {
    @Test func dangerousProjectGetsADedicatedDatabase() throws {
        let root = try fixture("laravel-dangerous")
        let report = ProjectScanner.scan(root)
        let o = SetupPlanner.recommendations(for: report)
        #expect(o.installFramework == nil)
        #expect(o.database == .dedicated)
        #expect(o.dedicatedName == "app_testing")
        #expect(o.addCoverageSource)
        let plan = SetupPlanner.plan(for: report, root: root, options: o)
        #expect(plan.map(\.id) == ["phpunit-xml", "create-db", "diagnostic"])
        guard case .writeFile(let path, let before, let after) = plan[0].kind else { Issue.record(); return }
        #expect(path == "phpunit.xml")
        #expect(before?.contains("DB_DATABASE") == false)
        #expect(after.contains("<env name=\"DB_DATABASE\" value=\"app_testing\"/>"))
        #expect(after.contains("<directory>app</directory>"))
        guard case .writeFile(_, nil, let test) = plan[2].kind else { Issue.record(); return }
        #expect(test.contains("class TestDeckDiagnosticTest"))   // PHPUnit project
    }

    @Test func projectWithoutFrameworkInstallsPest() throws {
        let root = try fixture("php-not-installed")
        var o = SetupPlanner.recommendations(for: ProjectScanner.scan(root))
        // PHPUnit is already declared in composer.json (it only needs `composer install`):
        // the wizard does not propose a second framework.
        #expect(o.installFramework == nil)
        o.installFramework = .pest
        let plan = SetupPlanner.plan(for: ProjectScanner.scan(root), root: root, options: o)
        #expect(plan.map(\.id).prefix(3) == ["autoload-tests", "install-pest", "init-pest"])
        #expect(plan.dropFirst().prefix(2).map(\.kind) == [.command(["composer", "require", "pestphp/pest", "--dev", "--with-all-dependencies"]),
                                                             .command(["vendor/bin/pest", "--init"])])
        guard case .writeFile("composer.json", _, let composer) = plan[0].kind else { Issue.record(); return }
        let json = try #require(try JSONSerialization.jsonObject(with: Data(composer.utf8)) as? [String: Any])
        #expect(((json["autoload-dev"] as? [String: Any])?["psr-4"] as? [String: String])?["Tests\\"] == "tests/")
        #expect(json["require-dev"] != nil)   // the rest of the file is intact
        guard case .writeFile(_, _, let test)? = plan.last?.kind else { Issue.record(); return }
        #expect(test.contains("test('the test environment works'"))
    }

    @Test func healthyProjectNeedsNothingButTheDiagnostic() throws {
        let root = try fixture("laravel-pest")
        let report = ProjectScanner.scan(root)
        let o = SetupPlanner.recommendations(for: report)
        #expect(o.database == .keep && !o.addCoverageSource && o.installFramework == nil)
        #expect(SetupPlanner.plan(for: report, root: root, options: o).map(\.id) == ["diagnostic"])
    }

    @Test func writeKeepsABackupAndStaysInsideTheProject() throws {
        let dir = try TempDir()
        let root = try dir.folder("app")
        let backups = dir.url.appendingPathComponent("backups")
        try "old".write(to: root.appendingPathComponent("phpunit.xml"), atomically: true, encoding: .utf8)
        let backup = try SetupPlanner.write("phpunit.xml", content: "new", root: root, backupDirectory: backups)
        #expect(try String(contentsOf: root.appendingPathComponent("phpunit.xml"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: try #require(backup), encoding: .utf8) == "old")
        #expect(throws: (any Error).self) { try SetupPlanner.write("../outside.txt", content: "x", root: root, backupDirectory: backups) }
        #expect(throws: (any Error).self) { try SetupPlanner.write("tests/../../outside.txt", content: "x", root: root, backupDirectory: backups) }
        #expect(throws: (any Error).self) { try SetupPlanner.write("/etc/hosts", content: "x", root: root, backupDirectory: backups) }
        // A new file in a new folder under a root reached through /private/tmp-like symlinks.
        try SetupPlanner.write("tests/Unit/New.php", content: "<?php", root: root, backupDirectory: backups)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("tests/Unit/New.php").path))
        #expect(!FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("outside.txt").path))
    }
}

@Suite struct ComposerJSONEditorTests {
    @Test func insertsAutoloadDevKeepingFormatting() throws {
        let text = "{\n    \"name\": \"a/b\",\n    \"require\": {\n        \"php\": \"^8.2\"\n    }\n}\n"
        let out = try #require(ComposerJSONEditor.addTestsAutoload(text))
        #expect(out.hasPrefix("{\n    \"name\": \"a/b\",\n    \"require\": {"))
        #expect(out.contains("    \"autoload-dev\": {\n        \"psr-4\": {\n            \"Tests\\\\\": \"tests/\""))
        #expect((try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]) != nil)
        #expect(ComposerJSONEditor.addTestsAutoload(out) == nil)          // already there
        #expect(ComposerJSONEditor.addTestsAutoload("{}") == "{\n    \"autoload-dev\": {\n        \"psr-4\": {\n            \"Tests\\\\\": \"tests/\"\n        }\n    }\n}")
    }
}
