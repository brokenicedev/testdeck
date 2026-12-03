import Foundation
import GRDB
import Testing
@testable import TestDeckKit

final class TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("tdstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func folder(_ name: String) throws -> URL {
        let u = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

@Suite struct AppDatabaseTests {
    @Test func migrationsCreateTheSchema() throws {
        let db = try AppDatabase.inMemory()
        try db.reader.read { db in
            #expect(try db.tableExists("project"))
            #expect(try db.tableExists("project_group"))
            let applied = try AppDatabase.migrator.appliedMigrations(db)
            #expect(applied == ["v1_projects", "v2_execution_profiles", "v3_history", "v4_run_configurations", "v5_coverage", "v6_quality", "v7_e2e", "v8_phpstan", "v9_quality_gate", "v10_pipelines", "v11_js_unit", "v12_full_configuration_runs", "v13_test_tags"])
        }
    }

    @Test func fileDatabaseSurvivesReopen() throws {
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("sub/testdeck.sqlite")
        let folder = try dir.folder("app")
        do {
            let store = ProjectStore(database: try AppDatabase.open(at: file))
            try store.addProject(at: folder)
        }
        let reopened = ProjectStore(database: try AppDatabase.open(at: file))
        #expect(try reopened.library().projects.map(\.name) == ["app"])
    }
}

@Suite struct ProjectStoreTests {
    let store: ProjectStore
    let dir: TempDir

    init() throws {
        store = ProjectStore(database: try AppDatabase.inMemory())
        dir = try TempDir()
    }

    @Test func addUsesFolderNameAndNormalizedPath() throws {
        let folder = try dir.folder("my-app")
        let project = try store.addProject(at: folder.appendingPathComponent("../my-app"))
        #expect(project.id != nil)
        #expect(project.name == "my-app")
        #expect(project.path == String(cString: realpath(folder.path, nil)))
        #expect(!project.isFavorite)
    }

    @Test func addingTheSameFolderTwiceReturnsTheExistingProject() throws {
        let folder = try dir.folder("app")
        let link = dir.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let a = try store.addProject(at: folder)
        let b = try store.addProject(at: link)
        #expect(a.id == b.id)
        #expect(try store.library().projects.count == 1)
    }

    @Test func rejectsFilesAndMissingFolders() throws {
        let file = dir.url.appendingPathComponent("composer.json")
        try "{}".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: ProjectStoreError.self) { try store.addProject(at: file) }
        #expect(throws: ProjectStoreError.self) { try store.addProject(at: dir.url.appendingPathComponent("missing")) }
    }

    @Test func renameFavoriteAndOpen() throws {
        let id = try #require(try store.addProject(at: dir.folder("app")).id)
        try store.renameProject(id, to: "  Shop API ")
        try store.setFavorite(id, true)
        let now = Date(timeIntervalSince1970: 1_000)
        try store.markOpened(id, at: now)
        let p = try #require(try store.library().project(id: id))
        #expect(p.name == "Shop API")
        #expect(p.isFavorite)
        #expect(p.lastOpenedAt == now)
        #expect(throws: ProjectStoreError.emptyName) { try store.renameProject(id, to: "   ") }
    }

    @Test func avatarColor() throws {
        let id = try #require(try store.addProject(at: dir.folder("app")).id)
        try store.setColor(id, " #14b8a6 ")
        #expect(try store.library().project(id: id)?.colorHex == "14B8A6")
        try store.setColor(id, nil)
        #expect(try store.library().project(id: id)?.colorHex == nil)
        try store.setColor(id, "")
        #expect(try store.library().project(id: id)?.colorHex == nil)
    }

    @Test func groupsAndDeletingAGroupUngroupsItsProjects() throws {
        let id = try #require(try store.addProject(at: dir.folder("app")).id)
        let g1 = try store.createGroup(named: "Clients")
        let g2 = try store.createGroup(named: "Internal")
        #expect(g2.sortOrder == g1.sortOrder + 1)
        try store.move(id, toGroup: g1.id)
        var lib = try store.library()
        #expect(lib.projects(in: g1).map(\.id) == [id])
        #expect(lib.ungrouped.isEmpty)

        try store.renameGroup(try #require(g1.id), to: "Customers")
        try store.deleteGroup(try #require(g1.id))
        lib = try store.library()
        #expect(lib.groups.map(\.name) == ["Internal"])
        #expect(lib.ungrouped.map(\.id) == [id])
    }

    @Test func removeDoesNotTouchTheFolder() throws {
        let folder = try dir.folder("app")
        let id = try #require(try store.addProject(at: folder).id)
        try store.removeProject(id)
        #expect(try store.library().projects.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func observationEmitsChanges() async throws {
        var iterator = store.observeLibrary().makeAsyncIterator()
        #expect(try await iterator.next()?.projects.isEmpty == true)
        try store.addProject(at: dir.folder("b-app"))
        try store.addProject(at: dir.folder("A-app"))
        var names: [String] = []
        while names.count < 2, let lib = try await iterator.next() { names = lib.projects.map(\.name) }
        #expect(names == ["A-app", "b-app"])
    }
}
