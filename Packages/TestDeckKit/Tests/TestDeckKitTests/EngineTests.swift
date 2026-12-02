import DeckProcess
import Foundation
import Testing
@testable import TestDeckKit

/// Collects events of a job and waits for `.finished`.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [RunEvent] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    func handler() -> ExecutionEngine.Handler {
        { event in
            self.lock.lock()
            self.events.append(event)
            var resume: CheckedContinuation<Void, Never>?
            if case .finished = event { self.done = true; resume = self.continuation; self.continuation = nil }
            self.lock.unlock()
            resume?.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { c in
            lock.lock()
            if done { lock.unlock(); c.resume() } else { continuation = c; lock.unlock() }
        }
    }

    var all: [RunEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var outcome: RunOutcome? {
        for e in all { if case .finished(let o, _) = e { return o } }
        return nil
    }
    var stdout: String {
        all.compactMap { if case .stdout(let d) = $0 { String(decoding: d, as: UTF8.self) } else { nil } }.joined()
    }
    var startedRoles: [RunJob.StepRole] {
        all.compactMap { if case .stepStarted(let r, _, _) = $0 { r } else { nil } }
    }
}

private func step(_ role: RunJob.StepRole, _ script: String, timeout: Duration? = nil) -> RunJob.Step {
    RunJob.Step(role: role, spec: ProcessSpec(executable: "/bin/sh", arguments: ["-c", script], timeout: timeout,
                                              terminationGrace: .milliseconds(300)))
}

@Suite struct ExecutionEngineTests {
    @Test func runsPreMainPostAndReportsExitCode() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [step(.pre, "echo pre"), step(.main, "echo main; exit 1"), step(.post, "echo post")]),
                            handler: log.handler())
        await log.wait()
        #expect(log.outcome == .completed(exitCode: 1))
        #expect(log.stdout == "pre\nmain\npost\n")
        #expect(log.startedRoles == [.pre, .main, .post])
    }

    @Test func failingPreCommandSkipsTheTests() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [step(.pre, "exit 3"), step(.main, "echo never")]), handler: log.handler())
        await log.wait()
        guard case .failedToRun(let msg) = log.outcome else { Issue.record("expected failedToRun"); return }
        #expect(msg.contains("exit 3"))
        #expect(!log.stdout.contains("never"))
    }

    @Test func sameResourceRunsOneAtATimeDifferentResourcesInParallel() async {
        let engine = ExecutionEngine()
        let a = EventLog(), b = EventLog(), c = EventLog()
        await engine.submit(RunJob(resourceKey: "p1", steps: [step(.main, "sleep 0.4; echo a")]), handler: a.handler())
        await engine.submit(RunJob(resourceKey: "p1", steps: [step(.main, "echo b")]), handler: b.handler())
        await engine.submit(RunJob(resourceKey: "p2", steps: [step(.main, "echo c")]), handler: c.handler())
        await c.wait()
        #expect(a.outcome == nil)  // p2 did not wait for p1
        await b.wait()
        #expect(a.outcome == .completed(exitCode: 0))
        if case .queued(let position) = b.all.first { #expect(position == 1) } else { Issue.record("b should be queued first") }
    }

    @Test func cancelStopsTheRunningJobAndSkipsPost() async throws {
        let engine = ExecutionEngine()
        let log = EventLog()
        let job = RunJob(resourceKey: "p", steps: [step(.main, "echo started; sleep 30"), step(.post, "echo post")])
        await engine.submit(job, handler: log.handler())
        while !log.stdout.contains("started") { try await Task.sleep(for: .milliseconds(20)) }
        await engine.cancel(job.id)
        await log.wait()
        #expect(log.outcome == .cancelled)
        #expect(!log.stdout.contains("post"))
        #expect(await !engine.isBusy("p"))
    }

    @Test func cancelAQueuedJob() async {
        let engine = ExecutionEngine()
        let first = EventLog(), second = EventLog()
        let queued = RunJob(resourceKey: "p", steps: [step(.main, "echo second")])
        await engine.submit(RunJob(resourceKey: "p", steps: [step(.main, "sleep 0.3")]), handler: first.handler())
        await engine.submit(queued, handler: second.handler())
        await engine.cancel(queued.id)
        await second.wait()
        #expect(second.outcome == .cancelled)
        #expect(second.startedRoles.isEmpty)
        await first.wait()
        #expect(first.outcome == .completed(exitCode: 0))
    }

    @Test func timeout() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [step(.main, "sleep 30", timeout: .milliseconds(200))]), handler: log.handler())
        await log.wait()
        #expect(log.outcome == .timedOut)
    }

    @Test func missingExecutable() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [RunJob.Step(role: .main, spec: ProcessSpec(executable: "/nope/php"))]),
                            handler: log.handler())
        await log.wait()
        guard case .failedToRun = log.outcome else { Issue.record("expected failedToRun"); return }
    }

    @Test func ansiIsStripped() {
        #expect(ANSI.strip("\u{1B}[32mOK\u{1B}[0m (3 tests)") == "OK (3 tests)")
        #expect(ANSI.strip("plain") == "plain")
    }
}

@Suite struct RunArgumentsTests {
    let method = DiscoveredTest(name: "test_addition", style: .phpunitMethod, file: "tests/Unit/MathTest.php", line: 3,
                                className: "Tests\\Unit\\MathTest")
    let pest = DiscoveredTest(name: "it creates a user (v2.0)", style: .pestFunction, file: "tests/Feature/UserTest.php", line: 9)

    @Test func scopes() {
        #expect(PHPRunArguments.arguments(for: .all, runner: .pest) == [])
        #expect(PHPRunArguments.arguments(for: .suite("Feature"), runner: .pest) == ["--testsuite", "Feature"])
        #expect(PHPRunArguments.arguments(for: .path("tests/Unit"), runner: .phpunit) == ["tests/Unit"])
    }

    @Test func singleTestUsesAnEscapedBoundedRegexAndItsFile() {
        #expect(PHPRunArguments.arguments(for: .tests([method]), runner: .phpunit)
                == ["--filter", #"/(?:Tests\\Unit\\MathTest\:\:test_addition)(?:$|#| with data set | with \()/"#, "tests/Unit/MathTest.php"])
        #expect(PHPRunArguments.arguments(for: .tests([pest]), runner: .pest)
                == ["--filter", #"/(?:it creates a user \(v2\.0\))(?:$|#| with data set | with \()/"#, "tests/Feature/UserTest.php"])
    }

    @Test func severalTestsInOneRegex() {
        let args = PHPRunArguments.arguments(for: .tests([method, pest]), runner: .pest)
        #expect(args == ["--filter", #"/(?:Tests\\Unit\\MathTest\:\:test_addition|it creates a user \(v2\.0\))(?:$|#| with data set | with \()/"#])
    }
}

@Suite struct DatabaseGuardTests {
    @Test func sharedDevelopmentDatabaseIsDangerous() throws {
        let root = try fixture("laravel-dangerous")
        let v = DatabaseGuard.evaluate(report: ProjectScanner.scan(root), profile: ExecutionProfile(projectId: 1, name: "L", kind: .local), root: root)
        #expect(v.level == .danger)
        #expect(v.database == "app")
    }

    @Test func profileEnvironmentCanMakeItSafe() throws {
        let root = try fixture("laravel-dangerous")
        let profile = ExecutionProfile(projectId: 1, name: "L", kind: .local, environment: ["DB_DATABASE": "app_testing"])
        let v = DatabaseGuard.evaluate(report: ProjectScanner.scan(root), profile: profile, root: root)
        #expect(v.level == .safe)
        #expect(v.database == "app_testing")
    }

    @Test func productionAppEnvIsDangerous() throws {
        let root = try fixture("laravel-pest")
        let profile = ExecutionProfile(projectId: 1, name: "L", kind: .local, environment: ["APP_ENV": "production"])
        #expect(DatabaseGuard.evaluate(report: ProjectScanner.scan(root), profile: profile, root: root).level == .danger)
        #expect(DatabaseGuard.evaluate(report: ProjectScanner.scan(root), profile: ExecutionProfile(projectId: 1, name: "L", kind: .local), root: root).level == .safe)
    }

    @Test func inheritedNameIsAWarningAndFingerprintTracksChanges() throws {
        let root = try fixture("laravel-host-override")
        let report = ProjectScanner.scan(root)
        let a = DatabaseGuard.evaluate(report: report, profile: ExecutionProfile(id: 1, projectId: 1, name: "L", kind: .local), root: root)
        let b = DatabaseGuard.evaluate(report: report, profile: ExecutionProfile(id: 1, projectId: 1, name: "L", kind: .local, environment: ["DB_HOST": "pgsql"]), root: root)
        #expect(a.level == .warning)
        #expect(b.level == .danger)          // same host as .env now
        #expect(a.fingerprint != b.fingerprint)
    }
}

@Suite struct DatabaseGuardExtendedTests {
    private func laravel(_ files: [String: String]) throws -> (TempDir, URL) {
        let dir = try TempDir()
        let root = try dir.folder("app")
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return (dir, root)
    }

    private let base: [String: String] = [
        "artisan": "",
        "composer.json": #"{"require":{"laravel/framework":"^11.0"},"require-dev":{"pestphp/pest":"^3.0"}}"#,
        "composer.lock": #"{"packages":[{"name":"laravel/framework","version":"v11.9.0"}],"packages-dev":[{"name":"pestphp/pest","version":"v3.0.0"}]}"#,
        "phpunit.xml": #"<phpunit><testsuites><testsuite name="Feature"><directory>tests/Feature</directory></testsuite></testsuites><php><env name="APP_ENV" value="testing"/><env name="DB_DATABASE" value="shop_testing"/></php></phpunit>"#,
        ".env": "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_DATABASE=shop\n",
        "tests/Feature/OrderTest.php": "<?php\nuse Illuminate\\Foundation\\Testing\\RefreshDatabase;\nuses(RefreshDatabase::class);\nit('works', fn () => true);\n",
        "tests/Feature/PlainTest.php": "<?php\n// RefreshDatabase is not used here\nit('works', fn () => true);\n",
    ]

    private func verdict(_ files: [String: String], env: [String: String] = [:], scope: Set<String>? = nil) throws -> DatabaseGuard.Verdict {
        let (keep, root) = try laravel(files)
        _ = keep
        let report = ProjectScanner.scan(root)
        let catalog = TestDiscovery.discover(root: root, report: report)
        let usage = DatabaseUsageScanner.scan(root: root, catalog: catalog)
        return DatabaseGuard.evaluate(report: report, profile: ExecutionProfile(projectId: 1, name: "P", kind: .local, environment: env),
                                      root: root, usage: usage, scopeFiles: scope)
    }

    @Test func dedicatedLocalDatabaseIsSafeEvenWithRefreshDatabase() throws {
        let v = try verdict(base)
        #expect(v.level == .safe, "\(v.reasons)")
        #expect(v.destructiveTraits == ["RefreshDatabase"])
        #expect(v.destructiveFiles == ["tests/Feature/OrderTest.php"])
        #expect(v.hostKind == .local)
        #expect(v.settings.first { $0.key == "DB_DATABASE" }?.source == "phpunit.xml")
    }

    @Test func traitsFollowTheScopeAndCommentsAreIgnored() throws {
        let v = try verdict(base, scope: ["tests/Feature/PlainTest.php"])
        #expect(v.destructiveTraits.isEmpty)
    }

    @Test func pestFileAppliesToEveryTest() throws {
        var files = base
        files["tests/Pest.php"] = "<?php\npest()->extend(Tests\\TestCase::class)->use(Illuminate\\Foundation\\Testing\\LazilyRefreshDatabase::class)->in('Feature');\n"
        let v = try verdict(files, scope: ["tests/Feature/PlainTest.php"])
        #expect(v.destructiveTraits == ["LazilyRefreshDatabase"])
        #expect(v.destructiveFiles == ["tests/Pest.php"])
    }

    @Test func externalHostWithDestructiveTestsIsDangerous() throws {
        let v = try verdict(base, env: ["DB_HOST": "db.example.com"])
        #expect(v.hostKind == .external)
        #expect(v.level == .danger)
        let quiet = try verdict(base, env: ["DB_HOST": "db.example.com"], scope: ["tests/Feature/PlainTest.php"])
        #expect(quiet.level == .warning)
    }

    @Test func productionLikeNameAndHosts() throws {
        #expect(try verdict(base, env: ["DB_DATABASE": "shop_prod"]).level == .danger)
        #expect(try verdict(base, env: ["DB_DATABASE": "product_catalog"]).level == .safe)  // "product" is not "prod"
        #expect(DatabaseGuard.classify(host: "192.168.1.20", composeServices: []) == .privateNetwork)
        #expect(DatabaseGuard.classify(host: "pgsql-test", composeServices: ["pgsql-test"]) == .container)
        #expect(DatabaseGuard.classify(host: "localhost", composeServices: []) == .local)
        #expect(DatabaseGuard.classify(host: "8.8.8.8", composeServices: []) == .external)
    }

    @Test func nonTestingAppEnvWithResetIsAWarning() throws {
        let v = try verdict(base, env: ["APP_ENV": "local"])
        #expect(v.level == .warning)
        #expect(v.blocksAutomaticRuns)
    }
}
