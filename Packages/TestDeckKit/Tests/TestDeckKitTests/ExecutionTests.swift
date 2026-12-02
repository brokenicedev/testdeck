import DeckProcess
import Foundation
import Testing
@testable import TestDeckKit

@Suite struct ComposerConstraintTests {
    private func ok(_ v: String, _ c: String) -> Bool? { ComposerConstraint.isSatisfied(SemanticVersion(v)!, by: c) }

    @Test func caretTildeRangesAndAlternatives() {
        #expect(ok("8.3.4", "^8.2") == true)
        #expect(ok("9.0.0", "^8.2") == false)
        #expect(ok("8.1.0", "^8.2") == false)
        #expect(ok("8.4.1", "~8.1") == true)
        #expect(ok("8.2.0", "~8.1.2") == false)
        #expect(ok("8.1.9", "~8.1.2") == true)
        #expect(ok("8.3.0", ">=8.1 <8.4") == true)
        #expect(ok("8.4.0", ">=8.1,<8.4") == false)
        #expect(ok("7.4.0", "^7.4|^8.0") == true)
        #expect(ok("8.5.0", "^7.4 || ^8.0") == true)
        #expect(ok("8.3.7", "8.3.*") == true)
        #expect(ok("8.4.0", "8.3.*") == false)
        #expect(ok("8.3.7", "8.3") == true)
        #expect(ok("8.3.7", "*") == true)
        #expect(ok("8.3.7", "dev-main") == nil)
    }
}

@Suite struct CommandBuilderTests {
    let root = URL(fileURLWithPath: "/work/shop")

    @Test func localRunsTheToolThroughTheProfilePHP() throws {
        let p = ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: "/opt/homebrew/opt/php@8.3/bin/php",
                                 environment: ["XDEBUG_MODE": "coverage"], timeoutSeconds: 120, extraArguments: ["--colors=never"])
        let spec = try CommandBuilder(root: root, profile: p, dockerPath: nil, baseEnvironment: ["PATH": "/usr/bin"])
            .tool("vendor/bin/pest", ["--filter", "it works"])
        #expect(spec.executable == "/opt/homebrew/opt/php@8.3/bin/php")
        #expect(spec.arguments == ["vendor/bin/pest", "--filter", "it works", "--colors=never"])
        #expect(spec.workingDirectory == "/work/shop")
        #expect(spec.environment == ["PATH": "/usr/bin", "XDEBUG_MODE": "coverage"])
        #expect(spec.timeout == .seconds(120))
    }

    @Test func sailExecsInTheServiceWithUserAndMappedPath() throws {
        let p = ExecutionProfile(projectId: 1, name: "Sail", kind: .sail, environment: ["APP_ENV": "testing"],
                                 service: "laravel.test", containerUser: "sail", containerPath: "/var/www/html")
        let b = CommandBuilder(root: root, profile: p, dockerPath: "/usr/local/bin/docker", baseEnvironment: [:])
        let spec = try b.tool("vendor/bin/phpunit", ["tests/Unit/FooTest.php"])
        #expect(spec.executable == "/usr/local/bin/docker")
        #expect(spec.arguments == ["compose", "--project-directory", "/work/shop", "exec", "-T", "-u", "sail", "-w", "/var/www/html",
                                   "-e", "APP_ENV=testing", "laravel.test", "php", "vendor/bin/phpunit", "tests/Unit/FooTest.php"])
        #expect(b.mapPath("tests/Unit/FooTest.php") == "/var/www/html/tests/Unit/FooTest.php")
        #expect(try b.runningServices().arguments == ["compose", "--project-directory", "/work/shop", "ps", "--status", "running", "--services"])
    }

    @Test func composeFilesAndContainer() throws {
        var p = ExecutionProfile(projectId: 1, name: "C", kind: .dockerCompose, composeFiles: ["docker/compose.test.yml"],
                                 service: "app", containerPath: "/app")
        var spec = try CommandBuilder(root: root, profile: p, dockerPath: "/d", baseEnvironment: [:]).php(["-v"])
        #expect(spec.arguments == ["compose", "--project-directory", "/work/shop", "-f", "/work/shop/docker/compose.test.yml",
                                   "exec", "-T", "-w", "/app", "app", "php", "-v"])
        p = ExecutionProfile(projectId: 1, name: "K", kind: .dockerContainer, phpBinary: "php8.3", container: "shop-php", containerPath: "/srv")
        spec = try CommandBuilder(root: root, profile: p, dockerPath: "/d", baseEnvironment: [:]).php(["-v"])
        #expect(spec.arguments == ["exec", "-i", "-w", "/srv", "shop-php", "php8.3", "-v"])
    }

    @Test func shellCommandsAndErrors() throws {
        let local = ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: "/usr/bin/php", workingDirectory: "backend")
        let spec = try CommandBuilder(root: root, profile: local, dockerPath: nil, baseEnvironment: [:]).shell("php artisan config:clear")
        #expect(spec.executable == "/bin/sh")
        #expect(spec.arguments == ["-c", "php artisan config:clear"])
        #expect(spec.workingDirectory == "/work/shop/backend")

        let noPHP = ExecutionProfile(projectId: 1, name: "L", kind: .local)
        #expect(throws: CommandBuilderError.phpNotConfigured) { try CommandBuilder(root: root, profile: noPHP, dockerPath: nil, baseEnvironment: [:]).php([]) }
        let sail = ExecutionProfile(projectId: 1, name: "S", kind: .sail, service: "laravel.test")
        #expect(throws: CommandBuilderError.dockerNotFound) { try CommandBuilder(root: root, profile: sail, dockerPath: nil, baseEnvironment: [:]).php([]) }
    }
}

@Suite struct ProfileStoreTests {
    let projects: ProjectStore
    let profiles: ProfileStore
    let projectId: Int64
    let dir: TempDir

    init() throws {
        let db = try AppDatabase.inMemory()
        projects = ProjectStore(database: db)
        profiles = ProfileStore(database: db)
        dir = try TempDir()
        projectId = try #require(try projects.addProject(at: dir.folder("app")).id)
    }

    @Test func firstIsDefaultAndDefaultIsUnique() throws {
        let a = try profiles.save(ExecutionProfile(projectId: projectId, name: "Local", kind: .local, phpBinary: "/usr/bin/php"))
        let b = try profiles.save(ExecutionProfile(projectId: projectId, name: "Sail", kind: .sail, service: "laravel.test"))
        #expect(a.isDefault && !b.isDefault)
        try profiles.makeDefault(try #require(b.id))
        let list = try profiles.profiles(projectId: projectId)
        #expect(list.map(\.name) == ["Sail", "Local"])
        #expect(list.filter(\.isDefault).count == 1)
        try profiles.delete(try #require(b.id))
        #expect(try profiles.profiles(projectId: projectId).map(\.isDefault) == [true])
    }

    @Test func roundTripsJSONColumns() throws {
        var p = ExecutionProfile(projectId: projectId, name: "C", kind: .dockerCompose, environment: ["A": "1"],
                                 composeFiles: ["a.yml"], service: "app", extraArguments: ["--stop-on-failure"],
                                 preCommands: ["php artisan migrate:fresh"])
        p = try profiles.save(p)
        var loaded = try #require(try profiles.profiles(projectId: projectId).first)
        #expect(abs(loaded.createdAt.timeIntervalSince(p.createdAt)) < 0.001)  // SQLite stores milliseconds
        loaded.createdAt = p.createdAt
        #expect(loaded == p)
    }

    @Test func refusesSecretsAndEmptyNames() {
        #expect(throws: ProfileStoreError.secretsInEnvironment(["DB_PASSWORD"])) {
            try profiles.save(ExecutionProfile(projectId: projectId, name: "L", kind: .local, environment: ["DB_PASSWORD": "x", "APP_ENV": "testing"]))
        }
        #expect(throws: ProfileStoreError.emptyName) { try profiles.save(ExecutionProfile(projectId: projectId, name: " ", kind: .local)) }
    }

    @Test func suggestionsOnlyWhenEmptyAndCascadeDelete() throws {
        let s = [ExecutionProfile(projectId: 0, name: "Sail", kind: .sail, service: "laravel.test"),
                 ExecutionProfile(projectId: 0, name: "Local PHP", kind: .local, phpBinary: "/usr/bin/php")]
        #expect(try profiles.insertSuggestionsIfEmpty(s, projectId: projectId).count == 2)
        #expect(try profiles.insertSuggestionsIfEmpty(s, projectId: projectId).isEmpty)
        #expect(try profiles.profiles(projectId: projectId).first?.name == "Sail")
        try projects.removeProject(projectId)
        #expect(try profiles.profiles(projectId: projectId).isEmpty)
    }
}

@Suite struct EnvironmentDetectionTests {
    @Test func suggestsSailThenLocal() throws {
        let root = try fixture("laravel-pest")
        let s = ProfileSuggestions.suggest(for: ProjectScanner.scan(root), projectId: 7, root: root, localPHP: "/usr/bin/php")
        #expect(s.map(\.kind) == [.sail, .local])
        #expect(s[0].service == "laravel.test")
        #expect(s[0].containerUser == "sail")
        #expect(s[1].phpBinary == "/usr/bin/php")
    }

    @Test func noDockerMeansLocalOnly() throws {
        let root = try fixture("laravel-dangerous")
        #expect(ProfileSuggestions.suggest(for: ProjectScanner.scan(root), projectId: 1, root: root, localPHP: "/usr/bin/php").map(\.kind) == [.local])
        #expect(ProfileSuggestions.suggest(for: ProjectScanner.scan(root), projectId: 1, root: root, localPHP: nil).isEmpty)
    }

    @Test func guessesTheAppService() {
        #expect(ProfileSuggestions.guessAppService(["pulse-dev-app", "pulse-pgsql", "pulse-pgsql-test", "pulse-redis"]) == "pulse-dev-app")
        #expect(ProfileSuggestions.guessAppService(["mysql", "php-fpm", "nginx"]) == "php-fpm")
        #expect(ProfileSuggestions.guessAppService(["mysql", "redis"]) == nil)
    }

    @Test func locatorSkipsBrokenSymlinksAndDuplicates() throws {
        let dir = try TempDir()
        let herd = try dir.folder("Library/Application Support/Herd/bin")
        let php = herd.appendingPathComponent("php84")
        try "#!/bin/sh\n".write(to: php, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: php.path)
        try FileManager.default.createSymbolicLink(atPath: herd.appendingPathComponent("php").path, withDestinationPath: "/nonexistent/php")
        try FileManager.default.createSymbolicLink(atPath: herd.appendingPathComponent("php83").path, withDestinationPath: php.path)
        let found = PHPLocator.installations(loginPATH: herd.path, home: dir.url.path).filter { $0.path.hasPrefix(dir.url.path) }
        // Broken "php" skipped; "php83" and "php84" are the same file, listed once.
        #expect(found.count == 1)
        #expect(found.first.map { String(cString: realpath($0.path, nil)) } == String(cString: realpath(php.path, nil)))
        #expect(found.first?.source.hasPrefix("Laravel Herd") == true)
    }
}

@Suite struct EnvironmentValidatorTests {
    /// A fake php that prints what the probe script would print.
    private func fakePHP(version: String, extensions: String, exit: Int = 0) throws -> (TempDir, String) {
        let dir = try TempDir()
        let path = dir.url.appendingPathComponent("php").path
        try "#!/bin/sh\nprintf '\(version)\\n\(extensions)\\n/etc/php.ini'\nexit \(exit)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return (dir, path)
    }

    @Test func localEnvironmentChecks() async throws {
        let (keep, php) = try fakePHP(version: "8.3.4", extensions: "core,json,pcov")
        _ = keep
        let root = try fixture("laravel-pest")
        let profile = ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: php)
        let r = await EnvironmentValidator.validate(profile: profile, root: root, report: ProjectScanner.scan(root),
                                                    dockerPath: nil, baseEnvironment: [:])
        #expect(r.phpVersion == "8.3.4")
        #expect(r.coverageDrivers == ["pcov"])
        let status = Dictionary(uniqueKeysWithValues: r.checks.map { ($0.id, $0.status) })
        #expect(status["php"] == .ok)
        #expect(status["php-constraint"] == .ok)  // ^8.3
        #expect(status["coverage"] == .ok)
        #expect(status["runner"] == .ok)          // vendor/bin/pest exists in the fixture
        #expect(!r.hasErrors)
    }

    @Test func wrongPHPVersionAndNoCoverage() async throws {
        let (keep, php) = try fakePHP(version: "8.1.2", extensions: "core")
        _ = keep
        let root = try fixture("laravel-pest")
        let r = await EnvironmentValidator.validate(profile: ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: php),
                                                    root: root, report: ProjectScanner.scan(root), dockerPath: nil, baseEnvironment: [:])
        let status = Dictionary(uniqueKeysWithValues: r.checks.map { ($0.id, $0.status) })
        #expect(status["php-constraint"] == .error)
        #expect(status["coverage"] == .warning)
        #expect(r.hasErrors)
    }

    @Test func brokenPHPStopsEarly() async throws {
        let (keep, php) = try fakePHP(version: "x", extensions: "", exit: 255)
        _ = keep
        let root = try fixture("laravel-pest")
        let r = await EnvironmentValidator.validate(profile: ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: php),
                                                    root: root, report: nil, dockerPath: nil, baseEnvironment: [:])
        #expect(r.checks.map(\.id) == ["php"])
        #expect(r.checks.first?.status == .error)
    }

    @Test func dockerMissing() async throws {
        let root = try fixture("laravel-pest")
        let r = await EnvironmentValidator.validate(profile: ExecutionProfile(projectId: 1, name: "S", kind: .sail, service: "laravel.test"),
                                                    root: root, report: nil, dockerPath: nil, baseEnvironment: [:])
        #expect(r.checks.map(\.id) == ["docker"])
        #expect(r.hasErrors)
    }
}

@Suite struct TrackedCommandTests {
    let root = URL(fileURLWithPath: "/work/shop")

    @Test func containerRunsWriteAPidFileAndCanBeStoppedInside() throws {
        let p = ExecutionProfile(projectId: 1, name: "Sail", kind: .sail, service: "laravel.test", containerUser: "sail",
                                 containerPath: "/var/www/html")
        let b = CommandBuilder(root: root, profile: p, dockerPath: "/d", baseEnvironment: [:])
        let t = try b.trackedTool("vendor/bin/phpunit", ["--testsuite", "Unit"], owner: "project1", runID: "R1")
        let tail = Array(t.run.arguments.suffix(9))
        #expect(tail == ["laravel.test", "sh", "-c", "mkdir -p /tmp/testdeck && echo $$ > /tmp/testdeck/project1-R1.pid && exec \"$@\"",
                         "testdeck", "php", "vendor/bin/phpunit", "--testsuite", "Unit"])
        #expect(t.run.commandLine.contains("exec -T -u sail -w /var/www/html laravel.test"))
        let stop = try #require(t.stop)
        #expect(stop.arguments.last?.contains("/tmp/testdeck/project1-R1.pid") == true)
        #expect(stop.arguments.last?.contains("vendor/bin/") == true)   // never kills an unrelated reused pid
        let cleanup = try #require(t.cleanupOrphans)
        #expect(cleanup.arguments.last?.contains("/tmp/testdeck/project1-*.pid") == true)
        #expect(t.run.environment?["WWWUSER"] == String(getuid()))
    }

    @Test func localRunsNeedNoContainerTracking() throws {
        let p = ExecutionProfile(projectId: 1, name: "L", kind: .local, phpBinary: "/usr/bin/php")
        let t = try CommandBuilder(root: root, profile: p, dockerPath: nil, baseEnvironment: [:])
            .trackedTool("vendor/bin/pest", [], owner: "project1", runID: "R1")
        #expect(t.run.arguments == ["vendor/bin/pest"])
        #expect(t.stop == nil && t.cleanupOrphans == nil)
    }

    @Test func stopScriptIsValidShell() async throws {
        // Syntax check with sh -n (the script itself relies on /proc, i.e. Linux containers).
        let script = CommandBuilder.stopScript(files: "/tmp/testdeck/x-*.pid", announce: true)
            + "; " + CommandBuilder.untrackedOrphansScript(projectPath: "/var/www/it's here")
        let out = try await ProcessRunner.capture(ProcessSpec(executable: "/bin/sh", arguments: ["-n", "-c", script]))
        #expect(out.result.succeeded, "\(out.stderrText)")
    }
}

@Suite struct HousekeepingStepTests {
    @Test func failingHousekeepingDoesNotBlockTheRun() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [
            RunJob.Step(role: .pre, spec: ProcessSpec(executable: "/bin/sh", arguments: ["-c", "echo cleaned; exit 1"]), isHousekeeping: true),
            RunJob.Step(role: .main, spec: ProcessSpec(executable: "/bin/sh", arguments: ["-c", "echo tests"])),
        ]), handler: log.handler())
        await log.wait()
        #expect(log.outcome == .completed(exitCode: 0))
        #expect(log.startedRoles == [.main])
        #expect(log.stdout == "cleaned\ntests\n")
    }

    @Test func stopCommandRunsWhenAStepIsStopped() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("td-stop-\(UUID())").path
        let engine = ExecutionEngine()
        let log = EventLog()
        let job = RunJob(resourceKey: "p", steps: [
            RunJob.Step(role: .main, spec: ProcessSpec(executable: "/bin/sh", arguments: ["-c", "echo go; sleep 30"], terminationGrace: .milliseconds(200)),
                        stop: ProcessSpec(executable: "/usr/bin/touch", arguments: [marker])),
        ])
        await engine.submit(job, handler: log.handler())
        while !log.stdout.contains("go") { try await Task.sleep(for: .milliseconds(20)) }
        await engine.cancel(job.id)
        await log.wait()
        #expect(log.outcome == .cancelled)
        #expect(FileManager.default.fileExists(atPath: marker))
        try? FileManager.default.removeItem(atPath: marker)
    }
}
