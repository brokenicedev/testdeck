import Foundation
import GRDB

public enum ProjectStoreError: Error, Equatable, LocalizedError {
    case notADirectory(String)
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .notADirectory(let path): "“\(path)” is not a folder."
        case .emptyName: "The name cannot be empty."
        }
    }
}

/// Everything shown in the sidebar, read in one consistent snapshot.
public struct ProjectLibrary: Sendable, Equatable {
    public var projects: [Project]
    public var groups: [ProjectGroup]

    public init(projects: [Project] = [], groups: [ProjectGroup] = []) {
        self.projects = projects
        self.groups = groups
    }

    public var favorites: [Project] { projects.filter(\.isFavorite) }
    public func projects(in group: ProjectGroup) -> [Project] { projects.filter { $0.groupId == group.id } }
    public var ungrouped: [Project] { projects.filter { $0.groupId == nil } }
    public func project(id: Int64?) -> Project? { projects.first { $0.id == id } }
}

/// Project and group operations. Only TestDeck's database is touched, never the project folder.
public struct ProjectStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: Observation

    /// Emits the library now and after every change (projects sorted by name).
    public func observeLibrary() -> AsyncValueObservation<ProjectLibrary> {
        ValueObservation
            .tracking { db in
                ProjectLibrary(
                    projects: try Project.order(Project.Columns.name.collating(.localizedCaseInsensitiveCompare)).fetchAll(db),
                    groups: try ProjectGroup.order(ProjectGroup.Columns.sortOrder, ProjectGroup.Columns.name).fetchAll(db)
                )
            }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func library() throws -> ProjectLibrary {
        try database.reader.read { db in
            ProjectLibrary(projects: try Project.fetchAll(db), groups: try ProjectGroup.fetchAll(db))
        }
    }

    // MARK: Projects

    /// Adds a folder. Adding a folder that is already in the library returns the existing project.
    @discardableResult
    public func addProject(at url: URL, groupId: Int64? = nil) throws -> Project {
        let path = try Self.normalizedDirectoryPath(url)
        return try database.writer.write { db in
            if let existing = try Project.filter(Project.Columns.path == path).fetchOne(db) {
                return existing
            }
            var project = Project(groupId: groupId, name: URL(fileURLWithPath: path).lastPathComponent, path: path)
            try project.insert(db)
            return project
        }
    }

    public func renameProject(_ id: Int64, to name: String) throws {
        let name = try Self.validName(name)
        try update(id) { $0.name = name }
    }

    public func setFavorite(_ id: Int64, _ isFavorite: Bool) throws {
        try update(id) { $0.isFavorite = isFavorite }
    }

    /// Avatar color as RRGGBB (nil = automatic from the name).
    public func setColor(_ id: Int64, _ hex: String?) throws {
        let clean = hex.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "").uppercased() }
        try update(id) { $0.colorHex = (clean?.isEmpty ?? true) ? nil : clean }
    }

    public func move(_ id: Int64, toGroup groupId: Int64?) throws {
        try update(id) { $0.groupId = groupId }
    }

    /// Minimum line coverage, 0…1 (nil removes it).
    public func setCoverageThreshold(_ id: Int64, _ value: Double?) throws {
        try update(id) { $0.coverageThreshold = value.map { min(max($0, 0), 1) } }
    }

    public func setGateRules(_ id: Int64, _ rules: QualityGateRules?) throws {
        try update(id) { $0.gateRules = rules == .defaults ? nil : rules }
    }

    public func markOpened(_ id: Int64, at date: Date = Date()) throws {
        try update(id) { $0.lastOpenedAt = date }
    }

    /// Removes the project from TestDeck (its files are not touched).
    public func removeProject(_ id: Int64) throws {
        _ = try database.writer.write { db in try Project.deleteOne(db, key: id) }
    }

    // MARK: Groups

    @discardableResult
    public func createGroup(named name: String) throws -> ProjectGroup {
        let name = try Self.validName(name)
        return try database.writer.write { db in
            let next = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder), -1) + 1 FROM project_group") ?? 0
            var group = ProjectGroup(name: name, sortOrder: next)
            try group.insert(db)
            return group
        }
    }

    public func renameGroup(_ id: Int64, to name: String) throws {
        let name = try Self.validName(name)
        try database.writer.write { db in
            guard var group = try ProjectGroup.fetchOne(db, key: id) else { return }
            group.name = name
            try group.update(db)
        }
    }

    /// Deletes the group; its projects become ungrouped.
    public func deleteGroup(_ id: Int64) throws {
        _ = try database.writer.write { db in try ProjectGroup.deleteOne(db, key: id) }
    }

    // MARK: Helpers

    private func update(_ id: Int64, _ change: @Sendable (inout Project) -> Void) throws {
        try database.writer.write { db in
            guard var project = try Project.fetchOne(db, key: id) else { return }
            change(&project)
            try project.update(db)
        }
    }

    /// Absolute path with symlinks resolved (so the same folder is never added twice).
    static func normalizedDirectoryPath(_ url: URL) throws -> String {
        let standardized = url.standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue else {
            throw ProjectStoreError.notADirectory(standardized)
        }
        guard let real = realpath(standardized, nil) else { return standardized }
        defer { free(real) }
        return String(cString: real)
    }

    static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectStoreError.emptyName }
        return trimmed
    }
}
