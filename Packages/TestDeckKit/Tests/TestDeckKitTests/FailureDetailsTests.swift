import Foundation
import Testing
@testable import TestDeckKit

@Suite struct TextDiffTests {
    @Test func marksChangedLines() {
        let d = TextDiff.lines(expected: "a\nb\nc", actual: "a\nB\nc\nd")
        #expect(d.map(\.kind) == [.same, .removed, .added, .same, .added])
        #expect(d.map(\.text) == ["a", "b", "B", "c", "d"])
    }

    @Test func identicalAndEmpty() {
        #expect(TextDiff.lines(expected: "x", actual: "x").map(\.kind) == [.same])
        #expect(TextDiff.lines(expected: "", actual: "y").map(\.kind) == [.removed, .added])
    }

    @Test func realPHPUnitArrayComparison() throws {
        // From the PHPUnit 11.5 fixture (test_arrays).
        let expected = "Array (\n    'a' => 1\n    'b' => Array (\n        0 => 2\n        1 => 3\n    )\n)"
        let actual = "Array (\n    'a' => 1\n    'b' => Array (\n        0 => 2\n        1 => 4\n    )\n)"
        let d = TextDiff.lines(expected: expected, actual: actual)
        #expect(d.filter { $0.kind != .same }.map(\.text) == ["        1 => 3", "        1 => 4"])
    }

    @Test func jsonIsNormalizedBeforeDiffing() throws {
        let (e, a) = try #require(TextDiff.normalizedJSON(expected: #"'{"b":2,"a":1}'"#, actual: #"{"a": 1, "b": 3}"#))
        let changed = TextDiff.lines(expected: e, actual: a).filter { $0.kind != .same }.map(\.text)
        #expect(changed == [#"  "b" : 2"#, #"  "b" : 3"#])
        #expect(TextDiff.normalizedJSON(expected: "hello", actual: "{}") == nil)
    }
}

@Suite struct StackTraceTests {
    @Test func mapsContainerAndRelativePaths() throws {
        let dir = try TempDir()
        let root = try dir.folder("app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tests/Unit"), withIntermediateDirectories: true)
        try "<?php".write(to: root.appendingPathComponent("tests/Unit/FooTest.php"), atomically: true, encoding: .utf8)
        let text = """
        /var/www/html/tests/Unit/FooTest.php:12
        /var/www/html/vendor/laravel/framework/src/Foo.php:99
        at tests/Unit/FooTest.php:30
        /var/www/nitrogen-packages/pulse/src/X.php:7
        Failed asserting that false is true.
        """
        let frames = StackTrace.frames(in: text, processRoot: "/var/www/html", localRoot: root)
        #expect(frames.map(\.line) == [12, 99, 30, 7])
        #expect(frames[0].relativePath == "tests/Unit/FooTest.php")
        #expect(frames[0].localFile?.lastPathComponent == "FooTest.php")
        #expect(frames[0].isProjectCode)
        #expect(!frames[1].isProjectCode)
        #expect(frames[1].localFile == nil)     // not on disk here
        #expect(frames[2].relativePath == "tests/Unit/FooTest.php")
        #expect(frames[3].relativePath == nil)  // outside the project, cannot be mapped
        #expect(frames[3].localFile == nil)
    }

    @Test func realPestDetails() throws {
        let frames = StackTrace.frames(in: "/project/tests/Feature/CasesTest.php:5\n", processRoot: "/project",
                                       localRoot: URL(fileURLWithPath: "/nonexistent"))
        #expect(frames.map(\.displayPath) == ["tests/Feature/CasesTest.php"])
    }
}

@Suite struct MarkdownExportTests {
    @Test func containsTheEssentials() {
        let o = TestOutcome(testId: "t", isDiscovered: true, name: "it compares strings", file: "tests/Feature/CasesTest.php",
                            line: 5, status: .failed, durationMs: 7, message: "Failed asserting that two strings are identical.",
                            expected: "'hello there'", actual: "'hello world'")
        let md = o.markdown(projectName: "shop")
        #expect(md.hasPrefix("### Failed: it compares strings"))
        #expect(md.contains("`tests/Feature/CasesTest.php:5`"))
        #expect(md.contains("**Expected**") && md.contains("'hello world'"))
    }
}
