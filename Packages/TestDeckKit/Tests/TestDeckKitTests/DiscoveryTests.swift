import Foundation
import Testing
@testable import TestDeckKit

func fixture(_ name: String) throws -> URL {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/projects/\(name)", withExtension: nil))
    return url
}

private func scan(_ name: String) throws -> DiscoveryReport {
    ProjectScanner.scan(try fixture(name))
}

private func ids(_ r: DiscoveryReport) -> [String] { r.issues.map(\.id) }

@Suite struct ProjectScannerTests {
    @Test func healthyLaravelPestProject() throws {
        let r = try scan("laravel-pest")
        #expect(r.isLaravel)
        #expect(r.php?.constraint == "^8.3")
        #expect(r.php?.laravelVersion == "12.1.0")
        #expect(r.php?.vendorInstalled == true)
        #expect(r.framework(.pest)?.installedVersion == "3.7.4")
        #expect(r.framework(.pest)?.configFiles == ["tests/Pest.php"])
        #expect(r.framework(.pest)?.binaryPresent == true)
        #expect(r.framework(.phpunit)?.installedVersion == "11.5.3")
        #expect(r.framework(.vitest)?.installedVersion == "2.1.8")
        #expect(r.framework(.pint) != nil)
        #expect(r.qualityTools.map(\.kind) == [.pint])
        #expect(r.node?.packageManager == .npm)
        #expect(r.phpunit?.suites.map(\.name) == ["Unit", "Feature"])
        #expect(r.phpunit?.sourceIncludes == ["app"])
        #expect(r.testDirectories == ["Feature", "Unit"])
        #expect(r.testDatabase?.isInMemorySQLite == true)
        #expect(r.testDatabase?.database?.source == "phpunit.xml")
        #expect(r.docker.composeFiles == ["compose.yaml"])
        #expect(r.docker.services == ["laravel.test", "mysql"])
        #expect(r.docker.sailInstalled)
        #expect(r.ci == [CIConfig(provider: .githubActions, path: ".github/workflows/tests.yml")])
        #expect(r.issues.isEmpty, "unexpected issues: \(ids(r))")
    }

    @Test func dangerousDatabaseIsAnError() throws {
        let r = try scan("laravel-dangerous")
        let db = try #require(r.testDatabase)
        #expect(db.database?.value == "app")
        #expect(db.database?.source == ".env")
        #expect(db.sharesDevelopmentDatabase)
        #expect(ids(r).first == "test-db-shared")
        #expect(r.issues.first?.severity == .error)
        #expect(ids(r).contains("suite-dir-missing-Feature"))
        #expect(!ids(r).contains("test-db-from-env"), "shared DB already reported as error")
        #expect(r.ci.map(\.provider) == [.jenkins])
    }

    @Test func hostOverrideIsNotSharedButWarns() throws {
        let r = try scan("laravel-host-override")
        let db = try #require(r.testDatabase)
        #expect(db.host == .init(value: "pgsql-test", source: "phpunit.xml"))
        #expect(db.database == .init(value: "laravel", source: ".env"))
        #expect(db.connection?.value == "pgsql")
        #expect(!db.sharesDevelopmentDatabase)
        #expect(ids(r) == ["test-db-from-env", "phpunit-no-source"])
        #expect(r.phpunit?.schemaVersion == "10.5")
        #expect(r.phpunit?.environmentValue("DB_PORT") == "5432")
    }

    @Test func nothingInstalled() throws {
        let r = try scan("php-not-installed")
        #expect(!r.isLaravel)
        #expect(r.testDatabase == nil)
        #expect(r.framework(.phpunit)?.installedVersion == nil)
        #expect(Set(ids(r)) == ["composer-lock-missing", "vendor-missing", "phpunit-config-missing", "tests-dir-missing"])
        #expect(r.issues.first?.id == "vendor-missing")
        #expect(r.issues.first { $0.id == "vendor-missing" }?.command == "composer install")
    }

    @Test func javascriptWithTwoLockFiles() throws {
        let r = try scan("js-two-lockfiles")
        #expect(r.php == nil)
        #expect(r.node?.packageManager == .yarn)
        #expect(r.node?.lockFiles == ["package-lock.json", "yarn.lock"])
        #expect(r.node?.pinnedVersion == "20.11.1")
        #expect(r.node?.engine == ">=20")
        #expect(r.framework(.jest)?.installedVersion == "29.7.0")
        #expect(r.framework(.jest)?.configFiles == ["jest.config.js"])
        #expect(r.framework(.eslint) != nil)
        #expect(Set(ids(r)) == ["multiple-lockfiles", "node-modules-missing"])
        #expect(r.issues.first { $0.id == "node-modules-missing" }?.command == "yarn install")
    }

    @Test func emptyFolder() throws {
        let r = try scan("empty")
        #expect(ids(r) == ["no-manifest"])
        #expect(r.frameworks.isEmpty)
    }

    @Test func pestPHPUnitMismatchAndBrokenXML() throws {
        let r = try scan("pest-mismatch")
        #expect(r.phpunit == nil)
        #expect(r.phpunitError != nil)
        #expect(ids(r).contains("pest-phpunit-mismatch"))
        #expect(ids(r).contains("phpunit-config-invalid"))
        #expect(ids(r).contains("pest-file-missing"))
        #expect(r.issues.prefix(2).allSatisfy { $0.severity == .error })
    }
}

@Suite struct DiscoveryParserTests {
    @Test func envFileSyntax() {
        let env = EnvFile(contents: """
        # comment
        APP_NAME="My App"
        export DB_HOST=127.0.0.1
        DB_DATABASE=shop # inline comment
        DB_PASSWORD='p#ss word'
        EMPTY=
        broken line
        URL=http://x/#anchor
        """)
        #expect(env["APP_NAME"] == "My App")
        #expect(env["DB_HOST"] == "127.0.0.1")
        #expect(env["DB_DATABASE"] == "shop")
        #expect(env["DB_PASSWORD"] == "p#ss word")
        #expect(env["EMPTY"] == "")
        #expect(env["URL"] == "http://x/#anchor")
        #expect(env.values.count == 6)
    }

    @Test func secretsAreMasked() {
        #expect(EnvFile.masked("DB_PASSWORD", "x") == "••••••")
        #expect(EnvFile.masked("APP_KEY", "base64:abc") == "••••••")
        #expect(EnvFile.masked("STRIPE_SECRET", "") == "(empty)")
        #expect(EnvFile.masked("DB_DATABASE", "shop") == "shop")
        #expect(EnvFile.masked("DB_HOST", nil) == nil)
    }

    @Test func semanticVersions() {
        #expect(SemanticVersion("v12.5.12")?.description == "12.5.12")
        #expect(SemanticVersion("3.8")?.description == "3.8.0")
        #expect(SemanticVersion("2.0.0-beta.1")?.major == 2)
        #expect(SemanticVersion("dev-main") == nil)
        #expect(SemanticVersion("10.5.0")! < SemanticVersion("11.0")!)
    }

    @Test func composeServices() {
        let yaml = """
        version: "3"
        services:
          app:
            image: php
            environment:
              - A=1
          "db":
            image: mysql
          # cache:
        volumes:
          data:
        """
        #expect(ComposeFile.serviceNames(yaml) == ["app", "db"])
    }

    @Test func packageManagerDetection() {
        #expect(ProjectScanner.packageManager(field: "pnpm@9.1.0", lockFiles: ["package-lock.json"]) == .pnpm)
        #expect(ProjectScanner.packageManager(field: nil, lockFiles: ["bun.lock"]) == .bun)
        #expect(ProjectScanner.packageManager(field: nil, lockFiles: []) == .npm)
    }

    @Test func phpunitCommentedSettingsAreIgnored() throws {
        let root = try fixture("laravel-pest")
        let config = try PHPUnitConfig.parse(root.appendingPathComponent("phpunit.xml"), relativeTo: root)
        #expect(config.file == "phpunit.xml")
        #expect(config.bootstrap == "vendor/autoload.php")
        #expect(config.environmentValue("DB_DATABASE") == ":memory:")
        #expect(config.variables.count == 3)
    }

    @Test func scanningDoesNotModifyTheProject() throws {
        let root = try fixture("laravel-pest")
        func listing() throws -> [String: Date] {
            var result: [String: Date] = [:]
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])!
            for case let url as URL in e {
                result[url.path] = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            return result
        }
        let before = try listing()
        _ = ProjectScanner.scan(root)
        #expect(try listing() == before)
    }
}
