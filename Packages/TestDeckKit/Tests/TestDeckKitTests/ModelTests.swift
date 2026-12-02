import Foundation
import Testing
@testable import TestDeckKit

@Suite struct TestStatusTests {
    @Test func onlyFinalStatusesArePersisted() {
        #expect(TestStatus.allCases.filter { !$0.isFinal } == [.notRun, .queued, .running])
    }

    @Test func failuresAreFailedAndError() {
        #expect(TestStatus.allCases.filter(\.isFailure) == [.failed, .error])
    }

    @Test func codableUsesStableRawValues() throws {
        let data = try JSONEncoder().encode([TestStatus.notRun, .risky])
        #expect(String(decoding: data, as: UTF8.self) == #"["notRun","risky"]"#)
    }
}

@Suite struct AppPathsTests {
    @Test func layoutAndPrepare() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tdpaths-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        #expect(paths.database.lastPathComponent == "testdeck.sqlite")
        let id = UUID()
        #expect(paths.runDirectory(id).path.hasSuffix("Runs/\(id.uuidString)"))
        try paths.prepare()
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: paths.runs.path, isDirectory: &isDir) && isDir.boolValue)
    }

    @Test func standardIsInApplicationSupport() {
        #expect(AppPaths.standard.root.path.hasSuffix("Library/Application Support/TestDeck"))
    }
}
