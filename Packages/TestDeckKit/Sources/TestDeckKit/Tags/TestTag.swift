import DeckLocalization
import Foundation
import GRDB

/// A tag the user puts on tests of any runner (PHP, JavaScript, E2E), e.g. "estimate".
/// Stored in TestDeck's database: the project is never touched.
///
/// Members are Test Explorer node ids. A tag on a folder, file, class or describe covers
/// everything below it, also the tests added later (see `TestTagging`).
public struct TestTag: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "test_tag"

    public var id: Int64?
    public var projectId: Int64
    public var name: String
    public var colorHex: String
    public var createdAt: Date

    public enum Columns {
        static let projectId = Column(CodingKeys.projectId)
        static let name = Column(CodingKeys.name)
    }

    public init(id: Int64? = nil, projectId: Int64, name: String, colorHex: String, createdAt: Date = Date()) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Colors offered for new tags, in order.
    public static let palette = ["#3B82F6", "#22C55E", "#F59E0B", "#EF4444", "#A855F7", "#14B8A6", "#EC4899", "#64748B"]
}

/// One tagged node (`TestTreeNode.id`).
struct TestTagMember: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "test_tag_member"
    var tagId: Int64
    var nodeId: String
}

public enum TestTagError: LocalizedError, Equatable {
    case emptyName
    case duplicateName(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: tr("A tag needs a name.")
        case .duplicateName(let name): tr("There is already a tag named “{1}”.", name)
        }
    }
}

/// A project's tags and what they contain.
public struct TestTagStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    /// Tags with their member node ids, kept up to date.
    public func observe(projectId: Int64) -> AsyncValueObservation<[TaggedNodes]> {
        ValueObservation.tracking { db in try Self.fetch(projectId, db) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func tags(projectId: Int64) throws -> [TaggedNodes] {
        try database.reader.read { db in try Self.fetch(projectId, db) }
    }

    private static func fetch(_ projectId: Int64, _ db: Database) throws -> [TaggedNodes] {
        let tags = try TestTag.filter(TestTag.Columns.projectId == projectId)
            .order(TestTag.Columns.name.collating(.localizedCaseInsensitiveCompare))
            .fetchAll(db)
        let members = try TestTagMember.fetchAll(db, sql: """
            SELECT m.* FROM test_tag_member m JOIN test_tag t ON t.id = m.tagId WHERE t.projectId = ?
            """, arguments: [projectId])
        let byTag = Dictionary(grouping: members, by: \.tagId).mapValues { Set($0.map(\.nodeId)) }
        return tags.map { TaggedNodes(tag: $0, nodeIds: byTag[$0.id ?? -1] ?? []) }
    }

    /// Creates the tag, or renames / recolors it when it has an id.
    @discardableResult
    public func save(_ tag: TestTag) throws -> TestTag {
        var t = tag
        t.name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.name.isEmpty else { throw TestTagError.emptyName }
        return try database.writer.write { db in
            let clash = try TestTag.filter(TestTag.Columns.projectId == t.projectId)
                .fetchAll(db)
                .contains { $0.id != t.id && $0.name.caseInsensitiveCompare(t.name) == .orderedSame }
            if clash { throw TestTagError.duplicateName(t.name) }
            try t.save(db)
            return t
        }
    }

    /// Deletes the tag (the tests are not touched).
    public func delete(tagId: Int64) throws {
        _ = try database.writer.write { db in try TestTag.deleteOne(db, key: tagId) }
    }

    /// Puts the tag on these nodes, or takes it off.
    public func set(_ tagged: Bool, nodeIds: [String], tagId: Int64) throws {
        try database.writer.write { db in
            for nodeId in nodeIds {
                if tagged {
                    try TestTagMember(tagId: tagId, nodeId: nodeId).insert(db, onConflict: .ignore)
                } else {
                    try db.execute(sql: "DELETE FROM test_tag_member WHERE tagId = ? AND nodeId = ?", arguments: [tagId, nodeId])
                }
            }
        }
    }
}

/// A tag and the nodes it was put on.
public struct TaggedNodes: Sendable, Hashable, Identifiable {
    public var tag: TestTag
    public var nodeIds: Set<String>
    public var id: Int64 { tag.id ?? -1 }

    public init(tag: TestTag, nodeIds: Set<String>) {
        self.tag = tag
        self.nodeIds = nodeIds
    }
}

/// What a tag covers in the Test Explorer tree.
public enum TestTagging {
    /// The tree restricted to the tag: a tagged node keeps everything below it, an untagged
    /// one stays only as the path to tagged nodes. Counts are recomputed.
    public static func filter(_ nodes: [TestTreeNode], members: Set<String>) -> [TestTreeNode] {
        nodes.compactMap { node in
            if members.contains(node.id) { return node }
            guard let children = node.children else { return nil }
            let kept = filter(children, members: members)
            guard !kept.isEmpty else { return nil }
            var copy = node
            copy.children = kept
            copy.testCount = kept.reduce(0) { $0 + $1.testCount }
            return copy
        }
    }

    /// The highest tagged nodes still in the tree: what a tag covers (Manage Tags counts). Nodes whose tests
    /// were all filtered out (e.g. a deleted folder) are dropped.
    public static func roots(_ nodes: [TestTreeNode], members: Set<String>) -> [TestTreeNode] {
        nodes.flatMap { node -> [TestTreeNode] in
            if members.contains(node.id) { return node.testCount > 0 ? [node] : [] }
            return roots(node.children ?? [], members: members)
        }
    }

    /// What to run for a filtered tree: a node that kept all its tests (`fullCounts`, by id,
    /// from the unfiltered tree) runs whole, so a folder still runs as a folder; a pruned one
    /// is replaced by its kept children, down to single tests.
    public static func runnable(_ nodes: [TestTreeNode], fullCounts: [String: Int]) -> [TestTreeNode] {
        nodes.flatMap { node -> [TestTreeNode] in
            if node.testCount == 0 { return [] }
            if node.children == nil || fullCounts[node.id] == node.testCount { return [node] }
            return runnable(node.children ?? [], fullCounts: fullCounts)
        }
    }

    /// Test count of every node, by id.
    public static func counts(_ nodes: [TestTreeNode]) -> [String: Int] {
        var counts = [String: Int]()
        func walk(_ nodes: [TestTreeNode]) {
            for node in nodes {
                counts[node.id] = node.testCount
                walk(node.children ?? [])
            }
        }
        walk(nodes)
        return counts
    }

    /// Tagged node ids no longer in the tree (renamed or deleted files).
    public static func missing(_ members: Set<String>, in nodes: [TestTreeNode]) -> Set<String> {
        var ids = Set<String>()
        func walk(_ nodes: [TestTreeNode]) {
            for node in nodes {
                ids.insert(node.id)
                walk(node.children ?? [])
            }
        }
        walk(nodes)
        return members.subtracting(ids)
    }
}
