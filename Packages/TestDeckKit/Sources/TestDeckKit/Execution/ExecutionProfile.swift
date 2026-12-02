import Foundation
import GRDB

/// Where and how a project's tests run: a local PHP binary, a Docker Compose service, Sail,
/// or a running container. A project can have several; one is the default.
/// Secrets are not stored here (see `ExecutionProfile.secretKeys`): they belong in
/// `.env.testing` or the container's environment.
public struct ExecutionProfile: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case local, dockerCompose, sail, dockerContainer

        public var displayName: String {
            switch self {
            case .local: "Local PHP"
            case .dockerCompose: "Docker Compose"
            case .sail: "Laravel Sail"
            case .dockerContainer: "Docker container"
            }
        }

        public var usesDocker: Bool { self != .local }
    }

    public var id: Int64?
    public var projectId: Int64
    public var name: String
    public var kind: Kind
    public var isDefault: Bool
    /// Local: absolute path of php. Containers: php inside the container (default "php").
    public var phpBinary: String?
    /// Local: folder to run in, relative to the project root (default: the root).
    public var workingDirectory: String?
    /// Extra environment variables (no secrets).
    public var environment: [String: String]
    /// Compose files relative to the root; empty uses Docker's default lookup.
    public var composeFiles: [String]
    /// Compose / Sail service.
    public var service: String?
    /// Container name or id (`dockerContainer`).
    public var container: String?
    public var containerUser: String?
    /// Path of the project root inside the container (path mapping local ↔ container).
    public var containerPath: String?
    public var timeoutSeconds: Int?
    public var extraArguments: [String]
    /// Shell commands run before / after the tests (user-defined, shown before running).
    public var preCommands: [String]
    public var postCommands: [String]
    public var maxParallel: Int?
    public var createdAt: Date

    public static let databaseTableName = "execution_profile"

    public init(id: Int64? = nil, projectId: Int64, name: String, kind: Kind, isDefault: Bool = false,
                phpBinary: String? = nil, workingDirectory: String? = nil, environment: [String: String] = [:],
                composeFiles: [String] = [], service: String? = nil, container: String? = nil,
                containerUser: String? = nil, containerPath: String? = nil, timeoutSeconds: Int? = nil,
                extraArguments: [String] = [], preCommands: [String] = [], postCommands: [String] = [],
                maxParallel: Int? = nil, createdAt: Date = Date()) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.kind = kind
        self.isDefault = isDefault
        self.phpBinary = phpBinary
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.composeFiles = composeFiles
        self.service = service
        self.container = container
        self.containerUser = containerUser
        self.containerPath = containerPath
        self.timeoutSeconds = timeoutSeconds
        self.extraArguments = extraArguments
        self.preCommands = preCommands
        self.postCommands = postCommands
        self.maxParallel = maxParallel
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Environment keys that look like secrets and are refused.
    public var secretKeys: [String] { environment.keys.filter(EnvFile.isSecret).sorted() }

    /// One-line description for lists.
    public var summary: String {
        switch kind {
        case .local: phpBinary.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No PHP selected"
        case .dockerCompose, .sail: "service \(service ?? "?")\(containerUser.map { " as \($0)" } ?? "")"
        case .dockerContainer: "container \(container ?? "?")"
        }
    }

    public enum Columns {
        public static let projectId = Column(CodingKeys.projectId)
        public static let name = Column(CodingKeys.name)
        public static let isDefault = Column(CodingKeys.isDefault)
        public static let createdAt = Column(CodingKeys.createdAt)
    }
}

public enum ProfileStoreError: Error, LocalizedError, Equatable {
    case secretsInEnvironment([String])
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .secretsInEnvironment(let keys):
            "\(keys.joined(separator: ", ")) look like secrets. TestDeck does not store secrets in profiles: put them in .env.testing or in the container's environment."
        case .emptyName: "The profile name cannot be empty."
        }
    }
}

/// CRUD for execution profiles. Exactly one default per project when any exist.
public struct ProfileStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    public func profiles(projectId: Int64) throws -> [ExecutionProfile] {
        try database.reader.read { db in try Self.request(projectId).fetchAll(db) }
    }

    public func observeProfiles(projectId: Int64) -> AsyncValueObservation<[ExecutionProfile]> {
        ValueObservation.tracking { db in try Self.request(projectId).fetchAll(db) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    private static func request(_ projectId: Int64) -> QueryInterfaceRequest<ExecutionProfile> {
        ExecutionProfile.filter(ExecutionProfile.Columns.projectId == projectId)
            .order(ExecutionProfile.Columns.isDefault.desc, ExecutionProfile.Columns.createdAt)
    }

    /// Inserts or updates. The first profile of a project becomes the default.
    @discardableResult
    public func save(_ profile: ExecutionProfile) throws -> ExecutionProfile {
        var profile = profile
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.name.isEmpty else { throw ProfileStoreError.emptyName }
        let secrets = profile.secretKeys
        guard secrets.isEmpty else { throw ProfileStoreError.secretsInEnvironment(secrets) }
        return try database.writer.write { db in
            let others = try ExecutionProfile.filter(ExecutionProfile.Columns.projectId == profile.projectId).fetchCount(db)
            if profile.id == nil && others == 0 { profile.isDefault = true }
            if profile.isDefault {
                try ExecutionProfile.filter(ExecutionProfile.Columns.projectId == profile.projectId)
                    .updateAll(db, ExecutionProfile.Columns.isDefault.set(to: false))
            }
            try profile.save(db)
            return profile
        }
    }

    public func makeDefault(_ id: Int64) throws {
        try database.writer.write { db in
            guard let profile = try ExecutionProfile.fetchOne(db, key: id) else { return }
            try ExecutionProfile.filter(ExecutionProfile.Columns.projectId == profile.projectId)
                .updateAll(db, ExecutionProfile.Columns.isDefault.set(to: false))
            try ExecutionProfile.filter(key: id).updateAll(db, ExecutionProfile.Columns.isDefault.set(to: true))
        }
    }

    /// Deletes a profile; if it was the default, the oldest remaining one becomes default.
    public func delete(_ id: Int64) throws {
        try database.writer.write { db in
            guard let profile = try ExecutionProfile.fetchOne(db, key: id) else { return }
            try profile.delete(db)
            if profile.isDefault, var next = try Self.request(profile.projectId).fetchOne(db) {
                next.isDefault = true
                try next.update(db)
            }
        }
    }

    /// Adds the suggested profiles when a project has none. Returns what was inserted.
    @discardableResult
    public func insertSuggestionsIfEmpty(_ suggestions: [ExecutionProfile], projectId: Int64) throws -> [ExecutionProfile] {
        try database.writer.write { db in
            guard try ExecutionProfile.filter(ExecutionProfile.Columns.projectId == projectId).fetchCount(db) == 0 else { return [] }
            var inserted: [ExecutionProfile] = []
            for (index, var p) in suggestions.enumerated() {
                p.projectId = projectId
                p.isDefault = index == 0
                p.createdAt = Date().addingTimeInterval(Double(index) * 0.001)
                try p.insert(db)
                inserted.append(p)
            }
            return inserted
        }
    }
}
