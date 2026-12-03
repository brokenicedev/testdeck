import Foundation
import Testing
@testable import TestDeckKit

@Suite struct TestTagTests {
    private func test(_ name: String, file: String) -> DiscoveredTest {
        DiscoveredTest(name: name, style: .pestFunction, file: file, line: 1)
    }

    private func leaf(_ id: String, file: String) -> TestTreeNode {
        TestTreeNode(id: id, name: id, kind: .test, children: nil, test: test(id, file: file), file: file, testCount: 1)
    }

    private func node(_ id: String, _ kind: TestTreeNode.Kind, _ children: [TestTreeNode]) -> TestTreeNode {
        TestTreeNode(id: id, name: id, kind: kind, children: children, testCount: children.reduce(0) { $0 + $1.testCount })
    }

    /// PHP: suite › Estimates/ › two files; Cypress: suite › one spec with two tests.
    private var tree: [TestTreeNode] {
        [node("php", .suite, [
            node("php/Estimates", .directory, [
                node("php/Estimates/A.php", .file, [leaf("a1", file: "A.php"), leaf("a2", file: "A.php")]),
                node("php/Estimates/B.php", .file, [leaf("b1", file: "B.php")]),
            ]),
            node("php/Other.php", .file, [leaf("o1", file: "Other.php")]),
        ]),
         node("cy", .suite, [
            node("cy/estimate.cy.js", .file, [leaf("e1", file: "estimate.cy.js"), leaf("e2", file: "estimate.cy.js")]),
         ])]
    }

    @Test func filterKeepsTaggedSubtreesAcrossRunners() {
        let filtered = TestTagging.filter(tree, members: ["php/Estimates", "e2"])
        #expect(filtered.map(\.id) == ["php", "cy"])
        #expect(filtered[0].children?.map(\.id) == ["php/Estimates"])
        #expect(filtered[0].testCount == 3)
        #expect(filtered[1].children?.first?.children?.map(\.id) == ["e2"])
        #expect(filtered[1].testCount == 1)
    }

    @Test func folderTagCoversTestsAddedLater() {
        // The next scan finds C.php in the tagged folder.
        let estimates = node("php/Estimates", .directory, tree[0].children![0].children!
                             + [node("php/Estimates/C.php", .file, [leaf("c1", file: "C.php")])])
        let later = [node("php", .suite, [estimates, tree[0].children![1]])]
        let filtered = TestTagging.filter(later, members: ["php/Estimates"])
        #expect(filtered[0].testCount == 4)
        #expect(filtered[0].children?.first?.children?.map(\.id).contains("php/Estimates/C.php") == true)
    }

    @Test func rootsAreTheHighestTaggedNodes() {
        let roots = TestTagging.roots(tree, members: ["php/Estimates", "php/Estimates/A.php", "e1"])
        #expect(roots.map(\.id) == ["php/Estimates", "e1"])
        #expect(TestTagging.missing(["php/Estimates", "php/Gone.php"], in: tree) == ["php/Gone.php"])
    }

    @Test func runnableKeepsWholeNodesAndSplitsPrunedOnes() {
        let full = TestTagging.counts(tree)
        // Tag on the Estimates folder and on one Cypress test: the folder runs whole,
        // the spec only with its kept test.
        let filtered = TestTagging.filter(tree, members: ["php/Estimates", "e2"])
        #expect(TestTagging.runnable(filtered, fullCounts: full).map(\.id) == ["php/Estimates", "e2"])
        // Nothing filtered: the suites run whole.
        #expect(TestTagging.runnable(tree, fullCounts: full).map(\.id) == ["php", "cy"])
    }

    @Test func storeSavesTagsAndMembers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try AppDatabase.inMemory()
        let project = try ProjectStore(database: database).addProject(at: folder)
        let store = TestTagStore(database: database)

        var tag = try store.save(TestTag(projectId: project.id!, name: " estimate ", colorHex: TestTag.palette[0]))
        #expect(tag.name == "estimate")
        #expect(throws: TestTagError.duplicateName("Estimate")) {
            try store.save(TestTag(projectId: project.id!, name: "Estimate", colorHex: TestTag.palette[1]))
        }
        #expect(throws: TestTagError.emptyName) { try store.save(TestTag(projectId: project.id!, name: "  ", colorHex: "#000000")) }

        try store.set(true, nodeIds: ["php/Estimates", "e2", "e2"], tagId: tag.id!)
        #expect(try store.tags(projectId: project.id!).first?.nodeIds == ["php/Estimates", "e2"])
        try store.set(false, nodeIds: ["e2"], tagId: tag.id!)
        #expect(try store.tags(projectId: project.id!).first?.nodeIds == ["php/Estimates"])

        tag.name = "quotes"
        try store.save(tag)
        #expect(try store.tags(projectId: project.id!).map(\.tag.name) == ["quotes"])
        try store.delete(tagId: tag.id!)
        #expect(try store.tags(projectId: project.id!).isEmpty)
        let orphans = try database.reader.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM test_tag_member") }
        #expect(orphans == 0)
    }
}
