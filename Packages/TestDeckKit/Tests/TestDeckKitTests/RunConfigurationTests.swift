import DeckProcess
import Foundation
import Testing
@testable import TestDeckKit

private func sh(_ role: RunJob.StepRole, _ script: String, label: String? = nil) -> RunJob.Step {
    RunJob.Step(role: role, spec: ProcessSpec(executable: "/bin/sh", arguments: ["-c", script]), label: label)
}

@Suite struct MultiStepEngineTests {
    @Test func runsEveryStepAndFailsIfAnyFailed() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [sh(.main, "echo unit; exit 1", label: "Step 1/2 · Unit"),
                                                             sh(.main, "echo feature", label: "Step 2/2 · Feature")]),
                            handler: log.handler())
        await log.wait()
        #expect(log.stdout == "unit\nfeature\n")
        #expect(log.outcome == .completed(exitCode: 1))
        let labels = log.all.compactMap { if case .stepStarted(_, let l, _) = $0 { l } else { nil } }
        #expect(labels == ["Step 1/2 · Unit", "Step 2/2 · Feature"])
    }

    @Test func stopOnFailureSkipsTheRemainingTestStepsButNotPost() async {
        let engine = ExecutionEngine()
        let log = EventLog()
        await engine.submit(RunJob(resourceKey: "p", steps: [sh(.main, "echo unit; exit 1"), sh(.main, "echo feature"), sh(.post, "echo post")],
                                   stopOnFailure: true), handler: log.handler())
        await log.wait()
        #expect(log.stdout == "unit\npost\n")
        #expect(log.outcome == .completed(exitCode: 1))
    }
}

@Suite struct PerStepJUnitTests {
    /// Two test steps, each printing a real JUnit report: both must end up in the results.
    @Test func eachStepsReportIsRead() async throws {
        let phpunit = try #require(Bundle.module.url(forResource: "Fixtures/output/phpunit-11.5/stderr.txt", withExtension: nil))
        let pest = try #require(Bundle.module.url(forResource: "Fixtures/output/pest-5.3/stderr.txt", withExtension: nil))
        let collector = RunOutputCollector(matcher: ResultMatcher(catalog: nil, projectPath: "/project"), directory: nil)
        let engine = ExecutionEngine()
        let log = EventLog()
        let logHandler = log.handler()
        let both: ExecutionEngine.Handler = { e in collector.record(e); logHandler(e) }
        await engine.submit(RunJob(resourceKey: "p", steps: [sh(.main, "cat '\(phpunit.path)' >&2; exit 1"),
                                                             sh(.main, "cat '\(pest.path)' >&2; exit 1")]), handler: both)
        await log.wait()
        var results: RunResults?
        for _ in 0..<50 {
            if let r = collector.take().results { results = r }
            try await Task.sleep(for: .milliseconds(10))
        }
        let r = try #require(results)
        #expect(r.outcomes.filter { $0.file?.hasPrefix("tests/Unit") == true }.count == 10)     // PHPUnit step
        #expect(r.outcomes.filter { $0.file?.hasPrefix("tests/Feature") == true }.count == 12)  // Pest step
    }
}

@Suite struct RunConfigurationStoreTests {
    let store: RunConfigurationStore
    let profiles: ProfileStore
    let projectId: Int64
    let dir: TempDir

    init() throws {
        let db = try AppDatabase.inMemory()
        store = RunConfigurationStore(database: db)
        profiles = ProfileStore(database: db)
        dir = try TempDir()
        projectId = try #require(try ProjectStore(database: db).addProject(at: dir.folder("app")).id)
    }

    private var unitThenFeature: RunConfiguration {
        RunConfiguration(projectId: projectId, name: "Unit + Feature",
                         steps: [.init(scope: .suite("Unit")), .init(name: "Billing", scope: .path("tests/Feature/Billing"), extraArguments: ["--stop-on-failure"])])
    }

    @Test func saveListDuplicateDelete() throws {
        let saved = try store.save(unitThenFeature)
        #expect(saved.summary == "Suite Unit → Billing")
        let copy = try store.duplicate(saved)
        #expect(copy.name == "Unit + Feature copy")
        #expect(copy.sortOrder == saved.sortOrder + 1)
        #expect(try store.configurations(projectId: projectId).map(\.name) == ["Unit + Feature", "Unit + Feature copy"])
        let loaded = try #require(try store.configuration(id: saved.id!))
        #expect(loaded.steps == saved.steps)
        try store.delete(copy.id!)
        #expect(try store.configurations(projectId: projectId).count == 1)
    }

    @Test func validation() {
        #expect(throws: RunConfigurationError.emptyName) { try store.save(RunConfiguration(projectId: projectId, name: " ", steps: [.init(scope: .all)])) }
        #expect(throws: RunConfigurationError.noSteps) { try store.save(RunConfiguration(projectId: projectId, name: "X", steps: [])) }
    }

    @Test func exportImportRoundTripWithoutIdsOrAbsolutePaths() throws {
        let sail = try profiles.save(ExecutionProfile(projectId: projectId, name: "Sail", kind: .sail, service: "laravel.test"))
        var config = unitThenFeature
        config.profileId = sail.id
        config.steps.append(.init(scope: .group("smoke")))
        let data = try RunConfigurationStore.export(try store.save(config), profiles: [sail])
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"profileName\" : \"Sail\""))
        #expect(!json.contains("\"projectId\"") && !json.contains("\"id\""))
        #expect(!json.contains(dir.url.path))

        let imported = try store.importConfiguration(data, projectId: projectId, profiles: [sail])
        #expect(imported.profileId == sail.id)
        #expect(imported.steps.map(\.scope) == [.suite("Unit"), .path("tests/Feature/Billing"), .group("smoke")])
        #expect(imported.steps[1].extraArguments == ["--stop-on-failure"])
        // Unknown profile name: falls back to the default (nil).
        #expect(try store.importConfiguration(data, projectId: projectId, profiles: []).profileId == nil)
        #expect(throws: RunConfigurationError.self) { try store.importConfiguration(Data("{}".utf8), projectId: projectId, profiles: []) }
    }

    @Test func deletingAProfileKeepsTheConfiguration() throws {
        let sail = try profiles.save(ExecutionProfile(projectId: projectId, name: "Sail", kind: .sail, service: "laravel.test"))
        var config = unitThenFeature
        config.profileId = sail.id
        let saved = try store.save(config)
        try profiles.delete(sail.id!)
        #expect(try store.configuration(id: saved.id!)?.profileId == nil)
    }

    @Test func groupScope() {
        #expect(PHPRunArguments.arguments(for: .group("smoke"), runner: .pest) == ["--group", "smoke"])
        let t = DiscoveredTest(name: "a", style: .pestFunction, file: "t.php", line: 1, groups: ["smoke"])
        let cat = TestCatalog(runner: .pest, suites: [.init(name: "S", roots: [], tests: [t], files: [])], unreadableFiles: [])
        #expect(RunScope.group("smoke").testIDs(in: cat) == [t.id])
    }
}
