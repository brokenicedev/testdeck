import Foundation
import GRDB

/// A saved, named run: one or more test steps in order (e.g. "Unit, then Feature").
public struct RunConfiguration: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public struct Step: Codable, Sendable, Hashable, Identifiable {
        public var id = UUID()
        /// Optional label shown in the console; defaults to the scope title.
        public var name: String?
        public var scope: RunScope
        /// Extra runner arguments for this step (e.g. --stop-on-failure, --order-by=random).
        public var extraArguments: [String]

        public init(name: String? = nil, scope: RunScope, extraArguments: [String] = []) {
            self.name = name
            self.scope = scope
            self.extraArguments = extraArguments
        }

        public var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? scope.title }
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

    public var summary: String { steps.map(\.title).joined(separator: " → ") }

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
    public var steps: [Step]

    public struct Step: Codable, Sendable, Equatable {
        public var name: String?
        public var scope: RunScope
        public var extraArguments: [String]
    }
}

public enum RunConfigurationError: Error, LocalizedError, Equatable {
    case emptyName, noSteps, unsupportedSchema(Int), invalidFile(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "The configuration needs a name."
        case .noSteps: "Add at least one step."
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
            collectCoverage: c.collectCoverage,
            steps: c.steps.map { .init(name: $0.name, scope: $0.scope, extraArguments: $0.extraArguments) })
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
                                 steps: file.steps.map { .init(name: $0.name, scope: $0.scope, extraArguments: $0.extraArguments) })
        c.collectCoverage = file.collectCoverage ?? false
        return try save(c)
    }
}
