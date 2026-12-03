import DeckLocalization
import Foundation

/// What Watch Mode runs when files change.
public enum WatchStrategy: String, Sendable, Codable, CaseIterable, Identifiable {
    /// The changed test files, and the tests of changed source files (`Foo.php` → `FooTest.php`,
    /// or tests that mention `Foo`).
    case related
    /// The whole test run, on any change.
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .related: tr("Related tests")
        case .all: tr("All tests")
        }
    }

    public var detail: String {
        switch self {
        case .related: tr("Changed test files and the tests that use the changed classes")
        case .all: tr("Every test, on any change")
        }
    }
}

/// Which changed files matter. Paths are relative to the project root.
public enum WatchFilter {
    /// Folders never watched: dependencies, caches, build output, VCS and IDE data.
    static let ignoredFolders: Set<String> = [
        ".git", ".idea", ".vscode", ".fleet", "node_modules", "storage", "vendor",
        ".phpunit.cache", ".pest", "coverage", "build", "dist", ".next", ".nuxt", ".turbo",
    ]

    /// Files that change the test configuration (scan again; may affect every test).
    static let configurationFiles: Set<String> = [
        "phpunit.xml", "phpunit.xml.dist", "phpunit.dist.xml", "composer.json", "composer.lock",
        "tests/Pest.php", "tests/TestCase.php", "tests/CreatesApplication.php",
    ]

    /// Kind of change for a relative path, or nil when it does not matter.
    /// `linkedPackages` are vendor/ paths that are symlinks to local packages: those are watched.
    public static func classify(_ relative: String, linkedPackages: [String] = []) -> WatchChangeKind? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasPrefix("../") else { return nil }
        let isLinked = linkedPackages.contains { relative == $0 || relative.hasPrefix($0 + "/") }
        let components = relative.split(separator: "/").map(String.init)
        let name = components.last ?? relative
        if name.hasPrefix(".") {
            return name.hasPrefix(".env") && components.count == 1 ? .configuration : nil
        }
        if name.hasSuffix("~") || name.hasSuffix(".swp") || name.hasSuffix(".tmp") { return nil }
        let folders = components.dropLast()
        if isLinked {
            // Inside a linked package: skip its own dependencies and caches.
            let inner = folders.dropFirst(3)
            if inner.contains(where: { ignoredFolders.contains($0) || $0.hasPrefix(".") }) { return nil }
        } else {
            if folders.contains(where: { ignoredFolders.contains($0) || $0.hasPrefix(".") }) { return nil }
            if relative.hasPrefix("bootstrap/cache/") || relative.hasPrefix("public/") { return nil }
        }
        if configurationFiles.contains(relative) { return .configuration }
        return name.hasSuffix(".php") ? .php : nil
    }
}

public enum WatchChangeKind: Sendable, Equatable {
    case php
    case configuration
}

/// What to do after a batch of changes.
public struct WatchDecision: Sendable, Equatable {
    /// Test discovery must run again (test files or configuration changed).
    public var rescan: Bool
    /// What to run, nil when nothing.
    public var scope: RunScope?
    /// Short explanation for the UI ("UserService.php → 4 tests").
    public var summary: String
    /// Changes that affect every test (configuration, base TestCase): not run automatically
    /// with the related strategy, the user decides.
    public var affectsAllTests: Bool
    /// The relevant changed files.
    public var changed: [String]

    public init(rescan: Bool, scope: RunScope?, summary: String, affectsAllTests: Bool = false, changed: [String]) {
        self.rescan = rescan
        self.scope = scope
        self.summary = summary
        self.affectsAllTests = affectsAllTests
        self.changed = changed
    }
}

public enum WatchPlanner {
    /// Relevant files among `paths` (relative), keeping their order, without duplicates.
    public static func relevant(_ paths: [String], linkedPackages: [String] = []) -> [(path: String, kind: WatchChangeKind)] {
        var seen = Set<String>()
        return paths.compactMap { path in
            guard seen.insert(path).inserted, let kind = WatchFilter.classify(path, linkedPackages: linkedPackages) else { return nil }
            return (path, kind)
        }
    }

    /// Decides what to run. `catalog` must already include the changes (rescan first when
    /// `needsRescan` says so). `source` reads a test file (relative path), used to find the
    /// tests that mention a changed class.
    public static func plan(changed: [(path: String, kind: WatchChangeKind)], catalog: TestCatalog,
                            strategy: WatchStrategy, source: (String) -> String?) -> WatchDecision {
        let paths = changed.map(\.path)
        guard !changed.isEmpty else { return WatchDecision(rescan: false, scope: nil, summary: "", changed: []) }
        let testFiles = Set(catalog.suites.flatMap(\.files))
        let rescan = needsRescan(changed, catalog: catalog)
        let configuration = changed.filter { $0.kind == .configuration }.map(\.path)
        let names = paths.map { ($0 as NSString).lastPathComponent }
        let label = names.count == 1 ? names[0] : tr("{1} files", "\(names.count)")

        if strategy == .all {
            return WatchDecision(rescan: rescan, scope: .all, summary: tr("{1} → all tests", "\(label)"), changed: paths)
        }
        if !configuration.isEmpty {
            let name = (configuration[0] as NSString).lastPathComponent
            return WatchDecision(rescan: rescan, scope: nil, summary: tr("{1} changed: it can affect every test", "\(name)"),
                                 affectsAllTests: true, changed: paths)
        }

        var files = Set<String>()
        for (path, _) in changed {
            if testFiles.contains(path) {
                files.insert(path)
            } else {
                files.formUnion(relatedTestFiles(for: path, testFiles: testFiles, source: source))
            }
        }
        // A change used by most tests (a base class, a helper) is like a configuration change.
        if files.count > 10, files.count * 2 > testFiles.count {
            return WatchDecision(rescan: rescan, scope: nil, summary: tr("{1} is used by {2} of {3} test files", "\(label)", "\(files.count)", "\(testFiles.count)"),
                                 affectsAllTests: true, changed: paths)
        }
        let tests = catalog.suites.flatMap(\.tests).filter { files.contains($0.file) }
        var seen = Set<String>()
        let unique = tests.filter { seen.insert($0.id).inserted }
        guard !unique.isEmpty else {
            return WatchDecision(rescan: rescan, scope: nil, summary: "\(label): no related tests", changed: paths)
        }
        let scope: RunScope = files.count == 1 ? .path(files.first!) : .tests(unique)
        let count = unique.count == 1 ? tr("1 test") : tr("{1} tests", "\(unique.count)")
        let where_ = files.count == 1 ? tr(" in {1}", "\((files.first! as NSString).lastPathComponent)") : tr(" in {1} files", "\(files.count)")
        return WatchDecision(rescan: rescan, scope: scope, summary: "\(label) → \(count)\(where_)", changed: paths)
    }

    /// Discovery must run again: a test file (or a PHP file inside a suite folder, maybe a new
    /// test) or the configuration changed.
    public static func needsRescan(_ changed: [(path: String, kind: WatchChangeKind)], catalog: TestCatalog) -> Bool {
        let roots = catalog.suites.flatMap(\.roots)
        let files = Set(catalog.suites.flatMap(\.files))
        return changed.contains { change in
            change.kind == .configuration || files.contains(change.path)
                || roots.contains { change.path == $0 || change.path.hasPrefix($0 + "/") }
        }
    }

    /// Test files related to a source file: same name + "Test" (`Foo.php` → `FooTest.php`),
    /// or that mention the class name as a word (imports, `Foo::`, `new Foo`).
    static func relatedTestFiles(for path: String, testFiles: Set<String>, source: (String) -> String?) -> Set<String> {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard !name.isEmpty else { return [] }
        var related = Set(testFiles.filter { ($0 as NSString).lastPathComponent == name + "Test.php" })
        for file in testFiles where !related.contains(file) {
            if let text = source(file), mentions(text, word: name) { related.insert(file) }
        }
        return related
    }

    /// `word` appears in `text` with no identifier character around it.
    static func mentions(_ text: String, word: String) -> Bool {
        var range = text.startIndex..<text.endIndex
        while let found = text.range(of: word, range: range) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : " "
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : " "
            if !isIdentifier(before), !isIdentifier(after) { return true }
            range = found.upperBound..<text.endIndex
        }
        return false
    }

    private static func isIdentifier(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
}
