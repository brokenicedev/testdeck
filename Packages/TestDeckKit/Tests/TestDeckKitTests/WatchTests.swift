import Foundation
import Testing
@testable import TestDeckKit

@Suite struct WatchFilterTests {
    @Test func classifiesProjectFiles() {
        #expect(WatchFilter.classify("app/Models/User.php") == .php)
        #expect(WatchFilter.classify("tests/Unit/UserTest.php") == .php)
        #expect(WatchFilter.classify("phpunit.xml") == .configuration)
        #expect(WatchFilter.classify("composer.lock") == .configuration)
        #expect(WatchFilter.classify("tests/Pest.php") == .configuration)
        #expect(WatchFilter.classify(".env.testing") == .configuration)
        #expect(WatchFilter.classify("config/.env") == nil)
        #expect(WatchFilter.classify("resources/js/app.ts") == nil)
        #expect(WatchFilter.classify("README.md") == nil)
    }

    @Test func ignoresDependenciesCachesAndEditorFiles() {
        #expect(WatchFilter.classify("vendor/laravel/framework/src/Foo.php") == nil)
        #expect(WatchFilter.classify("storage/framework/views/abc.php") == nil)
        #expect(WatchFilter.classify("bootstrap/cache/config.php") == nil)
        #expect(WatchFilter.classify("node_modules/x/y.php") == nil)
        #expect(WatchFilter.classify(".git/index") == nil)
        #expect(WatchFilter.classify("app/.User.php.swp") == nil)
        #expect(WatchFilter.classify("app/User.php~") == nil)
        #expect(WatchFilter.classify("/elsewhere/User.php") == nil)
    }

    @Test func watchesLinkedPackagesButNotTheirDependencies() {
        let links = ["vendor/brokenice/pulse"]
        #expect(WatchFilter.classify("vendor/brokenice/pulse/src/Http/Foo.php", linkedPackages: links) == .php)
        #expect(WatchFilter.classify("vendor/brokenice/pulse/tests/Unit/FooTest.php", linkedPackages: links) == .php)
        #expect(WatchFilter.classify("vendor/brokenice/pulse/vendor/x/y.php", linkedPackages: links) == nil)
        #expect(WatchFilter.classify("vendor/brokenice/other/src/Foo.php", linkedPackages: links) == nil)
    }
}

@Suite struct WatchPlannerTests {
    private func test(_ name: String, _ file: String, cls: String? = nil) -> DiscoveredTest {
        DiscoveredTest(name: name, style: .phpunitMethod, file: file, line: 1, className: cls)
    }

    private var catalog: TestCatalog {
        TestCatalog(runner: .phpunit, suites: [
            .init(name: "Unit", roots: ["tests/Unit"], tests: [
                test("test_a", "tests/Unit/InvoiceTest.php", cls: "Tests\\Unit\\InvoiceTest"),
                test("test_b", "tests/Unit/InvoiceTest.php", cls: "Tests\\Unit\\InvoiceTest"),
                test("test_c", "tests/Unit/MathTest.php", cls: "Tests\\Unit\\MathTest"),
            ], files: ["tests/Unit/InvoiceTest.php", "tests/Unit/MathTest.php"]),
            .init(name: "Feature", roots: ["tests/Feature"], tests: [
                test("test_d", "tests/Feature/CheckoutTest.php", cls: "Tests\\Feature\\CheckoutTest"),
            ], files: ["tests/Feature/CheckoutTest.php"]),
        ], unreadableFiles: [])
    }

    private let sources = [
        "tests/Unit/InvoiceTest.php": "use App\\Models\\Invoice;\nclass InvoiceTest {}",
        "tests/Unit/MathTest.php": "class MathTest { /* uses InvoiceLine only */ }",
        "tests/Feature/CheckoutTest.php": "use App\\Models\\Invoice;\n$i = Invoice::factory();",
    ]

    private func plan(_ paths: [String], _ strategy: WatchStrategy = .related, catalog: TestCatalog? = nil) -> WatchDecision {
        WatchPlanner.plan(changed: WatchPlanner.relevant(paths), catalog: catalog ?? self.catalog, strategy: strategy) { sources[$0] }
    }

    @Test func changedTestFileRunsThatFile() {
        let d = plan(["tests/Unit/MathTest.php"])
        #expect(d.scope == .path("tests/Unit/MathTest.php"))
        #expect(d.rescan)
        #expect(d.summary == "MathTest.php → 1 test in MathTest.php")
    }

    @Test func sourceFileRunsTestsByNameAndByMention() {
        let d = plan(["app/Models/Invoice.php"])
        guard case .tests(let tests) = d.scope else { Issue.record("expected tests, got \(String(describing: d.scope))"); return }
        #expect(Set(tests.map(\.name)) == ["test_a", "test_b", "test_d"])
        #expect(!d.rescan)
        #expect(d.summary == "Invoice.php → 3 tests in 2 files")
    }

    @Test func mentionMustBeAWholeWord() {
        #expect(WatchPlanner.mentions("use App\\Invoice;", word: "Invoice"))
        #expect(!WatchPlanner.mentions("InvoiceLine $x", word: "Invoice"))
        #expect(!WatchPlanner.mentions("$myInvoice", word: "Invoice"))
    }

    @Test func unrelatedSourceRunsNothing() {
        let d = plan(["app/Support/Clock.php"])
        #expect(d.scope == nil)
        #expect(!d.affectsAllTests)
        #expect(d.summary == "Clock.php: no related tests")
    }

    @Test func configurationChangeRescansButDoesNotRunEverything() {
        let d = plan(["phpunit.xml"])
        #expect(d.rescan)
        #expect(d.scope == nil)
        #expect(d.affectsAllTests)
    }

    @Test func allStrategyRunsEverything() {
        #expect(plan(["app/Support/Clock.php"], .all).scope == .all)
        #expect(plan(["README.md"], .all).scope == nil)
    }

    @Test func newFileInSuiteFolderTriggersRescan() {
        let d = plan(["tests/Unit/NewTest.php"])
        #expect(d.rescan)
    }

    @Test func baseClassUsedByMostTestsIsNotRunAutomatically() {
        let files = (0..<20).map { "tests/Unit/T\($0)Test.php" }
        let big = TestCatalog(runner: .phpunit, suites: [.init(name: "Unit", roots: ["tests/Unit"],
            tests: files.map { test("test_x", $0) }, files: files)], unreadableFiles: [])
        let d = WatchPlanner.plan(changed: WatchPlanner.relevant(["app/Support/Base.php"]), catalog: big, strategy: .related) { _ in "extends Base" }
        #expect(d.scope == nil)
        #expect(d.affectsAllTests)
    }

    @Test func ignoredFilesProduceNoDecision() {
        let d = plan(["vendor/foo/bar.php", "storage/logs/laravel.log"])
        #expect(d.changed.isEmpty)
        #expect(d.scope == nil)
    }
}

@Suite(.serialized) struct FileWatcherTests {
    @Test func reportsChangedFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("app"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = String(cString: realpath(dir.path, nil))
        let watcher = FileWatcher(paths: [real], latency: 0.05)
        try await Task.sleep(for: .milliseconds(300))
        try "<?php".write(to: dir.appendingPathComponent("app/User.php"), atomically: false, encoding: .utf8)

        let found = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await batch in watcher.events where batch.contains(real + "/app/User.php") { return true }
                return false
            }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            watcher.stop()
            return first
        }
        #expect(found)
    }
}
