import Foundation
import TestDeckKit

/// Tags on Test Explorer nodes: they group PHP, JavaScript and E2E tests (e.g. "estimate").
extension ProjectSession {
    /// Creates a tag with the next color of the palette and puts it on `nodeIds`.
    @discardableResult
    func createTag(named name: String, on nodeIds: [String]) throws -> TestTag? {
        guard let tagStore else { return nil }
        let color = TestTag.palette[tags.count % TestTag.palette.count]
        let tag = try tagStore.save(TestTag(projectId: projectID, name: name, colorHex: color))
        if let id = tag.id, !nodeIds.isEmpty { try tagStore.set(true, nodeIds: nodeIds, tagId: id) }
        return tag
    }

    func saveTag(_ tag: TestTag) throws {
        try tagStore?.save(tag)
    }

    func deleteTag(_ tag: TestTag) throws {
        if let id = tag.id { try tagStore?.delete(tagId: id) }
    }

    func setTag(_ tag: TestTag, _ tagged: Bool, on nodeIds: [String]) throws {
        if let id = tag.id { try tagStore?.set(tagged, nodeIds: nodeIds, tagId: id) }
    }

    /// Tags put directly on this node (not inherited from a folder above).
    func tags(on nodeId: String) -> [TestTag] {
        tags.filter { $0.nodeIds.contains(nodeId) }.map(\.tag)
    }
}
