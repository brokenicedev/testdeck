import Foundation
import Testing
@testable import TestDeckKit

@Suite struct PHPLexerTests {
    @Test func skipsCommentsStringsAndTracksLines() {
        let tokens = PHPLexer.tokenize("""
        <?php
        // it('comment')
        # test('hash comment')
        /* test('block') */
        $x = 'it(\\'quoted\\')';
        #[Test]
        foo();
        """)
        #expect(tokens.compactMap(\.identifier) == ["Test", "foo"])
        #expect(tokens.compactMap(\.string) == ["it('quoted')"])
        #expect(tokens.first { $0.identifier == "foo" }?.line == 7)
        #expect(tokens.contains { $0.isPunct("#[") })
    }

    @Test func heredocIsOneString() {
        let tokens = PHPLexer.tokenize("<?php\n$a = <<<EOT\n  test('no')\n  EOT;\nit('yes');\n")
        #expect(tokens.compactMap(\.identifier) == ["it"])
        #expect(tokens.first { $0.identifier == "it" }?.line == 5)
    }
}

@Suite struct PHPTestParserTests {
    private func source(_ path: String) throws -> String {
        try String(contentsOf: try fixture("laravel-pest").appendingPathComponent(path), encoding: .utf8)
    }

    @Test func phpunitClass() throws {
        let tests = PHPTestParser.phpunitTests(in: try source("tests/Unit/MathTest.php"), file: "tests/Unit/MathTest.php")
        #expect(tests.map(\.name) == ["test_addition", "it_divides", "multiplies", "testWithProvider"])
        #expect(Set(tests.compactMap(\.className)) == ["Tests\\Unit\\MathTest"])
        let divides = try #require(tests.first { $0.name == "it_divides" })
        #expect(divides.groups == ["slow", "math"])
        #expect(divides.id == "tests/Unit/MathTest.php::Tests\\Unit\\MathTest::it_divides")
        #expect(tests.first { $0.name == "multiplies" }?.groups == ["legacy"])
        #expect(tests.first { $0.name == "testWithProvider" }?.hasDataset == true)
        #expect(tests.first { $0.name == "test_addition" }?.line == 24)
    }

    @Test func pestFile() throws {
        let tests = PHPTestParser.pestTests(in: try source("tests/Feature/UserTest.php"), file: "tests/Feature/UserTest.php")
        #expect(tests.map(\.name) == [
            "users can be listed", "it creates a user", "it shows the profile", #"redirects to "login""#,
            "it inside arrow describe", "it is pending", "skipped one", "arch models",
        ])
        let byName = Dictionary(uniqueKeysWithValues: tests.map { ($0.name, $0) })
        #expect(byName["it creates a user"]?.hasDataset == true)
        #expect(byName["it creates a user"]?.groups == ["users", "db"])
        #expect(byName["it shows the profile"]?.describePath == ["profile"])
        #expect(byName[#"redirects to "login""#]?.describePath == ["profile", "when guest"])
        #expect(byName["it inside arrow describe"]?.describePath == ["arrow"])
        #expect(byName["it is pending"]?.isTodo == true)
        #expect(byName["skipped one"]?.isSkippedInSource == true)
        #expect(byName["it shows the profile"]?.id == "tests/Feature/UserTest.php::profile → it shows the profile")
        #expect(byName["users can be listed"]?.line == 11)
    }
}

@Suite struct TestDiscoveryTests {
    @Test func pestProjectUsesSuitesSuffixAndBothStyles() throws {
        let root = try fixture("laravel-pest")
        let report = ProjectScanner.scan(root)
        let catalog = TestDiscovery.discover(root: root, report: report)
        #expect(catalog.runner == .pest)
        #expect(catalog.suites.map(\.name) == ["Unit", "Feature"])
        #expect(catalog.suites[0].files == ["tests/Unit/MathTest.php"])
        #expect(catalog.suites[1].files == ["tests/Feature/Api/TokenTest.php", "tests/Feature/UserTest.php"])
        #expect(catalog.testCount == 4 + 8 + 1)
        #expect(catalog.fileCount == 3)
        #expect(catalog.allGroups == ["db", "legacy", "math", "slow", "users"])
    }

    @Test func phpunitProjectAndMissingSuiteFolder() throws {
        let root = try fixture("laravel-dangerous")
        let catalog = TestDiscovery.discover(root: root, report: ProjectScanner.scan(root))
        #expect(catalog.runner == .phpunit)
        #expect(catalog.suites.map(\.tests.count) == [1, 0])
    }

    @Test func noTestFramework() throws {
        let root = try fixture("js-two-lockfiles")
        #expect(TestDiscovery.discover(root: root, report: ProjectScanner.scan(root)) == .empty)
    }

    @Test func cacheReusesUnchangedFiles() throws {
        let root = try fixture("laravel-pest")
        let report = ProjectScanner.scan(root)
        let cache = TestDiscoveryCache()
        _ = TestDiscovery.discover(root: root, report: report, cache: cache)
        #expect(cache.misses == 3 && cache.hits == 0)
        _ = TestDiscovery.discover(root: root, report: report, cache: cache)
        #expect(cache.hits == 3)
    }

    @Test func excludesAndNormalization() {
        #expect(TestDiscovery.normalize("./tests/Unit/") == "tests/Unit")
    }
}

@Suite struct TestTreeTests {
    private func tree(sort: TestTreeSort = .source, include: (DiscoveredTest) -> Bool = { _ in true }) throws -> [TestTreeNode] {
        let root = try fixture("laravel-pest")
        return TestTreeBuilder.build(TestDiscovery.discover(root: root, report: ProjectScanner.scan(root)), sort: sort, include: include)
    }

    @Test func structure() throws {
        let nodes = try tree()
        #expect(nodes.map(\.name) == ["Unit", "Feature"])
        let feature = nodes[1]
        #expect(feature.testCount == 9)
        #expect(feature.children?.map(\.name) == ["Api", "UserTest.php"])
        #expect(feature.children?.first?.kind == .directory)
        #expect(feature.children?.first?.folderPath == "tests/Feature/Api")
        #expect(feature.runScope == .suite("Feature"))
        #expect(feature.children?.first?.runScope == .path("tests/Feature/Api"))
        let userFile = try #require(feature.children?.last)
        #expect(userFile.children?.map(\.name) == ["users can be listed", "it creates a user", "profile", "arrow", "it is pending", "skipped one", "arch models"])
        let profile = try #require(userFile.children?.first { $0.kind == .describe && $0.name == "profile" })
        #expect(profile.children?.map(\.name) == ["it shows the profile", "when guest"])
        #expect(profile.testCount == 2)
        let unitFile = try #require(nodes[0].children?.first)
        #expect(unitFile.children?.first?.kind == .testClass)
        #expect(unitFile.children?.first?.name == "MathTest")
        #expect(Set(nodes.flatMap(\.tests).map(\.id)).count == 13)
    }

    @Test func filterDropsEmptyBranches() throws {
        let nodes = try tree { $0.groups.contains("slow") }
        #expect(nodes.map(\.name) == ["Unit"])
        #expect(nodes.first?.tests.map(\.name) == ["it_divides"])
    }

    @Test func idsAreUniqueAcrossTheTree() throws {
        var ids: [String] = []
        func walk(_ n: [TestTreeNode]) { for x in n { ids.append(x.id); walk(x.children ?? []) } }
        walk(try tree(sort: .name))
        #expect(ids.count == Set(ids).count)
    }
}

@Suite struct SymlinkDiscoveryTests {
    /// Composer "path" repositories put a symlink in vendor/; suites may point inside it.
    @Test func suiteInsideSymlinkedVendorPackage() throws {
        let dir = try TempDir()
        let package = try dir.folder("packages/pulse/tests/Unit")
        try "<?php\nclass ATest extends TestCase { public function test_a() {} }\n"
            .write(to: package.appendingPathComponent("ATest.php"), atomically: true, encoding: .utf8)
        let project = try dir.folder("app")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("vendor/acme"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: project.appendingPathComponent("vendor/acme/pulse").path,
                                                   withDestinationPath: "../../../packages/pulse")
        let suite = PHPUnitConfig.Suite(name: "Pulse", directoryEntries: [.init(path: "./vendor/acme/pulse/tests/Unit", suffix: "Test.php")],
                                        files: [], excludes: [])
        let files = TestDiscovery.testFiles(for: suite, root: project)
        #expect(files == ["vendor/acme/pulse/tests/Unit/ATest.php"])
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(files[0]).path))
    }
}
