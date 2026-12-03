import Foundation
import Testing
@testable import TestDeckKit

@Suite struct PipelineTests {
    @Test func stepsSavedBeforePipelinesAreTestSteps() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","scope":{"suite":{"_0":"Unit"}},"extraArguments":["--stop-on-failure"]}"#
        let step = try JSONDecoder().decode(RunConfiguration.Step.self, from: Data(json.utf8))
        #expect(step.kind == .tests && step.command == nil && step.extraArguments == ["--stop-on-failure"])
        let again = try JSONDecoder().decode(RunConfiguration.Step.self, from: try JSONEncoder().encode(step))
        #expect(again == step)
    }

    @Test func consecutiveTestStepsShareARun() {
        var c = RunConfiguration(projectId: 1, name: "P", steps: [
            .init(kind: .pint), .init(scope: .suite("Unit")), .init(scope: .suite("Feature")),
            .init(kind: .command, command: "npm run build"), .init(scope: .all)])
        #expect(c.isPipeline)
        #expect(c.segments.map { $0.map(\.kind) } == [[.pint], [.tests, .tests], [.command], [.tests]])
        c.steps = [.init(scope: .all)]
        #expect(!c.isPipeline)
        c.applyGate = true
        #expect(c.isPipeline)
        #expect(c.summary == "All tests → Quality Gate")
    }

    @Test func preCommitCheckUsesTheProjectTools() {
        let full = RunConfiguration.preCommitCheck(projectId: 1, hasPint: true, hasPHPStan: true)
        #expect(full.steps.map(\.kind) == [.pint, .phpstan, .tests])
        #expect(full.applyGate && !full.stopOnFailure && full.name == "Pre-commit check")
        #expect(RunConfiguration.preCommitCheck(projectId: 1, hasPint: false, hasPHPStan: false).steps.map(\.kind) == [.tests])
        let js = RunConfiguration.preCommitCheck(projectId: 1, hasPint: true, hasPHPStan: false, hasJSTests: true)
        #expect(js.steps.map(\.kind) == [.pint, .tests, .jsTests])
        #expect(js.segments.count == 3 && js.isPipeline)
    }

    @Test func storedExportedAndImported() throws {
        let db = try AppDatabase.inMemory()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pid = try #require(try ProjectStore(database: db).addProject(at: dir).id)
        let store = RunConfigurationStore(database: db)
        var c = RunConfiguration.preCommitCheck(projectId: pid, hasPint: true, hasPHPStan: false)
        c.steps.insert(.init(kind: .command, command: "npm run build"), at: 1)
        let saved = try store.save(c)
        let savedID = try #require(saved.id)
        let loaded = try #require(try store.configuration(id: savedID))
        #expect(loaded.applyGate && loaded.steps.map(\.kind) == [.pint, .command, .tests])
        #expect(loaded.steps[1].command == "npm run build")

        let data = try RunConfigurationStore.export(loaded, profiles: [])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"applyGate\" : true") && text.contains("npm run build"))
        let imported = try store.importConfiguration(data, projectId: pid, profiles: [])
        #expect(imported.applyGate && imported.steps.map(\.kind) == [.pint, .command, .tests])

        var empty = c
        empty.steps = [.init(kind: .command, command: "  ")]
        #expect(throws: RunConfigurationError.emptyCommand) { try store.save(empty) }
    }
}
