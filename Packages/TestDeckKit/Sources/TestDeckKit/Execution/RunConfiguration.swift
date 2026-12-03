import Foundation
import GRDB

/// A saved, named run: one or more test steps in order (e.g. "Unit, then Feature").
public struct RunConfiguration: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public struct Step: Codable, Sendable, Hashable, Identifiable {
        /// What a step runs. Steps other than tests make the configuration a pipeline.
        public enum Kind: String, Codable, Sendable, CaseIterable {
            /// The project's test runner on `scope`.
            case tests
            /// `pint --test`: never changes files.
            case pint
            /// `phpstan analyse` with the project's phpstan.neon.
            case phpstan
            /// A shell command in the project root on this Mac (e.g. `npm run build`).
            case command
            /// Every Vitest / Jest test of the project, on this Mac.
            case jsTests
        }

        public var id = UUID()
        public var kind: Kind = .tests
        /// Optional label shown in the console; defaults to the scope title.
        public var name: String?
        public var scope: RunScope
        /// Extra runner arguments for this step (e.g. --stop-on-failure, --order-by=random).
        public var extraArguments: [String]
        /// The shell command of a `.command` step.
        public var command: String?

        public init(name: String? = nil, scope: RunScope, extraArguments: [String] = []) {
            self.name = name
            self.scope = scope
            self.extraArguments = extraArguments
        }

        public init(kind: Kind, name: String? = nil, command: String? = nil) {
            self.kind = kind
            self.name = name
            self.scope = .all
            self.extraArguments = []
            self.command = command
        }

        /// Runner options that leave tests out: a step using one is not a run of every test.
        public static let narrowingOptions = ["--filter", "--exclude-filter", "--group", "--exclude-group", "--testsuite",
                                              "--exclude-testsuite", "--covers", "--uses", "--test-suffix", "--dirty"]

        /// A tests step that runs every test of the project (counts as a full run for the
        /// Quality Gate and the dashboard, like "Run All").
        public var runsEveryTest: Bool {
            guard kind == .tests, scope == .all else { return false }
            return !extraArguments.contains { arg in
                // A path or a test name given as a plain argument also narrows the run.
                !arg.hasPrefix("-") || Self.narrowingOptions.contains { arg == $0 || arg.hasPrefix($0 + "=") }
            }
        }

        private enum CodingKeys: String, CodingKey { case id, kind, name, scope, extraArguments, command }

        /// Steps saved before pipelines have no kind: they are test steps.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .tests
            name = try c.decodeIfPresent(String.self, forKey: .name)
            scope = try c.decodeIfPresent(RunScope.self, forKey: .scope) ?? .all
            extraArguments = try c.decodeIfPresent([String].self, forKey: .extraArguments) ?? []
            command = try c.decodeIfPresent(String.self, forKey: .command)
        }

        public var title: String {
            if let name, !name.isEmpty { return name }
            switch kind {
            case .tests: return scope.title
            case .pint: return "Code style (Pint)"
            case .phpstan: return "Static analysis (PHPStan)"
            case .command: return command.flatMap { $0.isEmpty ? nil : $0 } ?? "Command"
            case .jsTests: return "JavaScript tests"
            }
        }
    }

    public var id: Int64?
    public var projectId: Int64
    public var name: String
    /// nil: the project's default profile at run time.
    public var profileId: Int64?
    /// Skip the remaining steps after a failing one.
    public var stopOnFailure: Bool
    public var steps: [Step]
    public var sortOrder: Int
    public var createdAt: Date
    /// Run with code coverage (needs Xdebug or PCOV and a <source> in phpunit.xml).
    public var collectCoverage: Bool = false
    /// Judge the result with the project's Quality Gate at the end.
    public var applyGate: Bool = false

    public static let databaseTableName = "run_configuration"

    public init(id: Int64? = nil, projectId: Int64, name: String, profileId: Int64? = nil, stopOnFailure: Bool = true,
                steps: [Step], sortOrder: Int = 0, createdAt: Date = Date()) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.profileId = profileId
        self.stopOnFailure = stopOnFailure
        self.steps = steps
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var summary: String { steps.map(\.title).joined(separator: " → ") + (applyGate ? " → Quality Gate" : "") }

    /// Runs other tools than the tests, or ends with the gate: run step by step as a pipeline.
    public var isPipeline: Bool { applyGate || steps.contains { $0.kind != .tests } }

    /// Consecutive test steps run as one test run (one history entry); every other step alone.
    public var segments: [[Step]] {
        var result: [[Step]] = []
        for step in steps {
            if step.kind == .tests, let last = result.last, last.first?.kind == .tests {
                result[result.count - 1].append(step)
            } else {
                result.append([step])
            }
        }
        return result
    }

    /// "Pre-commit check": style, static analysis, every test, then the gate. Tools the
    /// project does not have are left out.
    public static func preCommitCheck(projectId: Int64, hasPint: Bool, hasPHPStan: Bool, hasJSTests: Bool = false) -> RunConfiguration {
        var steps: [Step] = []
        if hasPint { steps.append(Step(kind: .pint)) }
        if hasPHPStan { steps.append(Step(kind: .phpstan)) }
        steps.append(Step(scope: .all))
        if hasJSTests { steps.append(Step(kind: .jsTests)) }
        var c = RunConfiguration(projectId: projectId, name: preCommitName, stopOnFailure: false, steps: steps)
        c.applyGate = true
        return c
    }

    public static let preCommitName = "Pre-commit check"

    public enum Columns {
        public static let projectId = Column(CodingKeys.projectId)
        public static let sortOrder = Column(CodingKeys.sortOrder)
        public static let name = Column(CodingKeys.name)
    }
}

/// Portable form of a configuration (export / import, sharing with colleagues). No ids, no
/// absolute paths (scopes use project-relative paths), the profile by name only.
public struct RunConfigurationExport: Codable, Sendable, Equatable {
    public static let currentSchema = 1
    public var schemaVersion: Int
    public var name: String
    public var profileName: String?
    public var stopOnFailure: Bool
    public var collectCoverage: Bool?
    public var applyGate: Bool?
    public var steps: [Step]

    public struct Step: Codable, Sendable, Equatable {
        public var kind: RunConfiguration.Step.Kind?
        public var name: String?
        public var scope: RunScope
        public var extraArguments: [String]
        public var command: String?
    }
}

public enum RunConfigurationError: Error, LocalizedError, Equatable {
    case emptyName, noSteps, emptyCommand, unsupportedSchema(Int), invalidFile(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "The configuration needs a name."
        case .noSteps: "Add at least one step."
        case .emptyCommand: "A command step needs the command to run."
        case .unsupportedSchema(let v): "This file was made by a newer TestDeck (format \(v))."
        case .invalidFile(let reason): "Not a TestDeck run configuration: \(reason)"
        }
    }
}

public struct RunConfigurationStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    public func observe(projectId: Int64) -> AsyncValueObservation<[RunConfiguration]> {
        ValueObservation.tracking { db in try Self.request(projectId).fetchAll(db) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func configurations(projectId: Int64) throws -> [RunConfiguration] {
        try database.reader.read { db in try Self.request(projectId).fetchAll(db) }
    }

    public func configuration(id: Int64) throws -> RunConfiguration? {
        try database.reader.read { db in try RunConfiguration.fetchOne(db, key: id) }
    }

    private static func request(_ projectId: Int64) -> QueryInterfaceRequest<RunConfiguration> {
        RunConfiguration.filter(RunConfiguration.Columns.projectId == projectId)
            .order(RunConfiguration.Columns.sortOrder, RunConfiguration.Columns.name)
    }

    @discardableResult
    public func save(_ configuration: RunConfiguration) throws -> RunConfiguration {
        var c = configuration
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.name.isEmpty else { throw RunConfigurationError.emptyName }
        guard !c.steps.isEmpty else { throw RunConfigurationError.noSteps }
        if c.steps.contains(where: { $0.kind == .command && ($0.command ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) {
            throw RunConfigurationError.emptyCommand
        }
        return try database.writer.write { db in
            if c.id == nil {
                c.sortOrder = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder), -1) + 1 FROM run_configuration WHERE projectId = ?",
                                                arguments: [c.projectId])) ?? 0
            }
            try c.save(db)
            return c
        }
    }

    @discardableResult
    public func duplicate(_ configuration: RunConfiguration) throws -> RunConfiguration {
        var copy = configuration
        copy.id = nil
        copy.name = "\(configuration.name) copy"
        copy.createdAt = Date()
        copy.steps = copy.steps.map { var s = $0; s.id = UUID(); return s }
        return try save(copy)
    }

    public func delete(_ id: Int64) throws {
        _ = try database.writer.write { db in try RunConfiguration.deleteOne(db, key: id) }
    }

    // MARK: Export / import

    public static func export(_ c: RunConfiguration, profiles: [ExecutionProfile]) throws -> Data {
        let file = RunConfigurationExport(
            schemaVersion: RunConfigurationExport.currentSchema, name: c.name,
            profileName: profiles.first { $0.id == c.profileId }?.name, stopOnFailure: c.stopOnFailure,
            collectCoverage: c.collectCoverage, applyGate: c.applyGate ? true : nil,
            steps: c.steps.map { .init(kind: $0.kind == .tests ? nil : $0.kind, name: $0.name, scope: $0.scope,
                                       extraArguments: $0.extraArguments, command: $0.command) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// Imports into a project; the profile is matched by name (else the default is used).
    @discardableResult
    public func importConfiguration(_ data: Data, projectId: Int64, profiles: [ExecutionProfile]) throws -> RunConfiguration {
        let file: RunConfigurationExport
        do {
            file = try JSONDecoder().decode(RunConfigurationExport.self, from: data)
        } catch {
            throw RunConfigurationError.invalidFile(error.localizedDescription)
        }
        guard file.schemaVersion <= RunConfigurationExport.currentSchema else { throw RunConfigurationError.unsupportedSchema(file.schemaVersion) }
        let profileId = file.profileName.flatMap { name in profiles.first { $0.name == name }?.id }
        var c = RunConfiguration(projectId: projectId, name: file.name, profileId: profileId, stopOnFailure: file.stopOnFailure,
                                 steps: file.steps.map { e in
                                     var step = RunConfiguration.Step(name: e.name, scope: e.scope, extraArguments: e.extraArguments)
                                     step.kind = e.kind ?? .tests
                                     step.command = e.command
                                     return step
                                 })
        c.collectCoverage = file.collectCoverage ?? false
        c.applyGate = file.applyGate ?? false
        return try save(c)
    }
}
