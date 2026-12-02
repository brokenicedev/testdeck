import Foundation

/// Tests found in a project, grouped by phpunit.xml suite.
public struct TestCatalog: Sendable, Equatable {
    public struct Suite: Sendable, Equatable, Identifiable {
        public var name: String
        /// Folders as written in phpunit.xml (relative to the root).
        public var roots: [String]
        public var tests: [DiscoveredTest]
        public var files: [String]
        public var id: String { name }
    }

    public var runner: FrameworkKind?
    public var suites: [Suite]
    /// Files that could not be read.
    public var unreadableFiles: [String]

    public var testCount: Int { suites.reduce(0) { $0 + $1.tests.count } }
    public var fileCount: Int { Set(suites.flatMap(\.files)).count }
    public var allGroups: [String] { Array(Set(suites.flatMap { $0.tests.flatMap(\.groups) })).sorted() }

    public init(runner: FrameworkKind?, suites: [Suite], unreadableFiles: [String]) {
        self.runner = runner
        self.suites = suites
        self.unreadableFiles = unreadableFiles
    }

    public static let empty = TestCatalog(runner: nil, suites: [], unreadableFiles: [])
}

/// Remembers parsed files by modification date and size, so a rescan only re-reads what
/// changed (spec §31: incremental scan). Safe to share between tasks.
public final class TestDiscoveryCache: @unchecked Sendable {
    private struct Entry {
        var modified: Date
        var size: Int
        var runner: FrameworkKind
        var tests: [DiscoveredTest]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    public private(set) var hits = 0
    public private(set) var misses = 0

    public init() {}

    func tests(for url: URL, file: String, driver: any FrameworkDriver) -> [DiscoveredTest]? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? -1
        lock.lock()
        if let e = entries[url.path], e.modified == modified, e.size == size, e.runner == driver.kind {
            hits += 1
            lock.unlock()
            return e.tests
        }
        misses += 1
        lock.unlock()
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let tests = driver.discoverTests(inSource: source, file: file)
        lock.lock()
        entries[url.path] = Entry(modified: modified, size: size, runner: driver.kind, tests: tests)
        lock.unlock()
        return tests
    }
}

/// Static test discovery: lists the files PHPUnit would load (suites, suffixes, excludes)
/// and parses them. Read-only.
public enum TestDiscovery {
    public static func discover(root: URL, report: DiscoveryReport, cache: TestDiscoveryCache = TestDiscoveryCache()) -> TestCatalog {
        guard let driver = FrameworkRegistry.phpRunner(for: report) else { return .empty }

        let configSuites = report.phpunit?.suites ?? []
        let suites = configSuites.isEmpty
            ? [PHPUnitConfig.Suite(name: "Tests", directoryEntries: [.init(path: "tests", suffix: "Test.php")], files: [], excludes: [])]
            : configSuites

        var unreadable: [String] = []
        let result = suites.map { suite -> TestCatalog.Suite in
            let files = testFiles(for: suite, root: root)
            var tests: [DiscoveredTest] = []
            for file in files {
                let url = root.appendingPathComponent(file)
                if let found = cache.tests(for: url, file: file, driver: driver) {
                    tests += found
                } else {
                    unreadable.append(file)
                }
            }
            return TestCatalog.Suite(name: suite.name, roots: suite.directories.map(normalize) + suite.files.map(normalize),
                                     tests: tests, files: files)
        }
        return TestCatalog(runner: driver.kind, suites: result, unreadableFiles: Array(Set(unreadable)).sorted())
    }

    /// Relative paths of the files a suite includes, sorted.
    static func testFiles(for suite: PHPUnitConfig.Suite, root: URL) -> [String] {
        let fm = FileManager.default
        let excludes = suite.excludes.map(normalize)
        func excluded(_ path: String) -> Bool {
            excludes.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        var files = Set<String>()
        for dir in suite.directoryEntries {
            let base = normalize(dir.path)
            // Relative paths from the enumerator: correct even when the folder (or a parent,
            // e.g. a Composer "path" repository in vendor/) is a symlink.
            guard let enumerator = fm.enumerator(atPath: root.appendingPathComponent(base).path) else { continue }
            while let item = enumerator.nextObject() as? String {
                let name = (item as NSString).lastPathComponent
                if name.hasPrefix(".") || name == "node_modules" {
                    if enumerator.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { enumerator.skipDescendants() }
                    continue
                }
                guard name.hasSuffix(dir.suffix), enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
                let relative = base.isEmpty ? item : base + "/" + item
                if !excluded(relative) { files.insert(relative) }
            }
        }
        for file in suite.files.map(normalize) where fm.fileExists(atPath: root.appendingPathComponent(file).path) {
            files.insert(file)
        }
        return files.sorted()
    }

    /// "./tests/Unit/" → "tests/Unit"
    static func normalize(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        while p.hasPrefix("./") { p.removeFirst(2) }
        while p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
