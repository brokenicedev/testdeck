import Foundation
import GRDB

/// A folder the user added to TestDeck. TestDeck only stores the path: the project's files
/// are never changed by adding, renaming or removing it here.
public struct Project: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var groupId: Int64?
    public var name: String
    /// Normalized absolute path (symlinks resolved), unique.
    public var path: String
    public var isFavorite: Bool
    public var colorHex: String?
    public var createdAt: Date
    public var lastOpenedAt: Date?
    /// Minimum line coverage (0…1); nil = no threshold.
    public var coverageThreshold: Double?
    /// Quality Gate rules; nil = the defaults.
    public var gateRules: QualityGateRules?

    public static let databaseTableName = "project"

    public init(id: Int64? = nil, groupId: Int64? = nil, name: String, path: String, isFavorite: Bool = false,
                colorHex: String? = nil, createdAt: Date = Date(), lastOpenedAt: Date? = nil) {
        self.id = id
        self.groupId = groupId
        self.name = name
        self.path = path
        self.isFavorite = isFavorite
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.lastOpenedAt = lastOpenedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Whether the folder still exists (it may have been moved or deleted outside TestDeck).
    public var folderExists: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    public enum Columns {
        public static let groupId = Column(CodingKeys.groupId)
        public static let name = Column(CodingKeys.name)
        public static let path = Column(CodingKeys.path)
        public static let isFavorite = Column(CodingKeys.isFavorite)
        public static let lastOpenedAt = Column(CodingKeys.lastOpenedAt)
    }
}

/// User-defined group of projects (shown as a sidebar section, like LaraDeck's SidebarGroup).
public struct ProjectGroup: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var name: String
    public var sortOrder: Int

    public static let databaseTableName = "project_group"

    public init(id: Int64? = nil, name: String, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public enum Columns {
        public static let name = Column(CodingKeys.name)
        public static let sortOrder = Column(CodingKeys.sortOrder)
    }
}
