import Foundation

/// Node of the Test Explorer tree: suite → folders → file → class / describe → test.
/// A view-only structure built from a `TestCatalog` (see DATA_MODEL.md §2).
public struct TestTreeNode: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case suite, directory, file, testClass, describe, test
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// nil for tests (leaves), so `List(children:)` shows no disclosure triangle.
    public var children: [TestTreeNode]?
    public var test: DiscoveredTest?
    /// File and line to open in the editor.
    public var file: String?
    public var line: Int?
    public var testCount: Int
    /// Folder path relative to the root (directories), for "Run folder".
    public var folderPath: String?
    /// Suite name (suite nodes).
    public var suiteName: String?

    /// What "Run" on this node executes.
    public var runScope: RunScope {
        switch kind {
        case .suite: suiteName.map(RunScope.suite) ?? .tests(tests)
        case .directory: folderPath.map(RunScope.path) ?? .tests(tests)
        case .file: file.map(RunScope.path) ?? .tests(tests)
        case .testClass, .describe, .test: .tests(tests)
        }
    }

    /// Combined scope for a multiple selection.
    public static func runScope(for nodes: [TestTreeNode]) -> RunScope {
        if nodes.count == 1 { return nodes[0].runScope }
        var seen = Set<String>()
        return .tests(nodes.flatMap(\.tests).filter { seen.insert($0.id).inserted })
    }

    /// A Cypress node (runs with Cypress, not PHP).
    public var isE2E: Bool { id.hasPrefix(TestTreeBuilder.cypressSuiteID) }

    /// A Vitest / Jest node (runs with Node, not PHP).
    public var isJSUnit: Bool { id.hasPrefix(TestTreeBuilder.jsUnitSuiteID) }

    /// A Playwright node (runs with Playwright, not PHP).
    public var isPlaywright: Bool { id.hasPrefix(TestTreeBuilder.playwrightSuiteID) }

    /// Runs with PHPUnit / Pest.
    public var isPHP: Bool { !isE2E && !isJSUnit && !isPlaywright }

    /// Every test below this node (itself for a test).
    public var tests: [DiscoveredTest] {
        if let test { return [test] }
        return (children ?? []).flatMap(\.tests)
    }
}

public enum TestTreeSort: String, Sendable, CaseIterable {
    /// Alphabetical at every level.
    case name
    /// Folders and files by name, tests in source order.
    case source
}

public enum TestTreeBuilder {
    /// Builds the tree, keeping only tests that match `include`. Empty branches are dropped.
    public static func build(_ catalog: TestCatalog, sort: TestTreeSort = .source,
                             include: (DiscoveredTest) -> Bool = { _ in true }) -> [TestTreeNode] {
        catalog.suites.compactMap { suite in
            let tests = suite.tests.filter(include)
            guard !tests.isEmpty else { return nil }
            let suiteID = "suite:\(suite.name)"
            let byFile = Dictionary(grouping: tests, by: \.file)
            let commonRoot = suite.roots.count == 1 ? suite.roots[0] : nil

            // Files placed in nested folders below the suite root.
            var root = Folder()
            for (file, fileTests) in byFile {
                var relative = file
                if let commonRoot, file.hasPrefix(commonRoot + "/") { relative = String(file.dropFirst(commonRoot.count + 1)) }
                var parts = relative.split(separator: "/").map(String.init)
                let fileName = parts.removeLast()
                root.insert(path: parts, file: FileEntry(path: file, name: fileName, tests: fileTests))
            }
            let children = root.nodes(prefix: suiteID, sort: sort, folder: commonRoot)
            return TestTreeNode(id: suiteID, name: suite.name, kind: .suite, children: children,
                                testCount: tests.count, suiteName: suite.name)
        }
    }

    /// ID of the Cypress suite node.
    public static let cypressSuiteID = "suite:e2e:cypress"

    /// The Cypress specs as one more suite ("E2E · Cypress"): folders below the common folder
    /// of the specs, then spec → describe → test.
    public static func buildCypress(_ catalog: CypressCatalog, sort: TestTreeSort = .source,
                                    include: (DiscoveredTest) -> Bool = { _ in true }) -> TestTreeNode? {
        buildJavaScript(catalog.specs, style: .cypress, suiteID: cypressSuiteID, name: "E2E · Cypress", sort: sort, include: include)
    }

    /// ID of the Playwright suite node.
    public static let playwrightSuiteID = "suite:e2e:playwright"

    public static func buildPlaywright(_ catalog: PlaywrightCatalog, sort: TestTreeSort = .source,
                                       include: (DiscoveredTest) -> Bool = { _ in true }) -> TestTreeNode? {
        buildJavaScript(catalog.specs, style: .playwright, suiteID: playwrightSuiteID, name: "E2E · Playwright", sort: sort, include: include)
    }

    /// ID of the Vitest / Jest suite node.
    public static let jsUnitSuiteID = "suite:js:unit"

    /// The Vitest / Jest test files as one more suite ("JS · Vitest").
    public static func buildJSUnit(_ catalog: JSUnitCatalog, sort: TestTreeSort = .source,
                                   include: (DiscoveredTest) -> Bool = { _ in true }) -> TestTreeNode? {
        buildJavaScript(catalog.specs, style: .jsUnit, suiteID: jsUnitSuiteID, name: "JS · \(catalog.framework.displayName)",
                        sort: sort, include: include)
    }

    private static func buildJavaScript(_ specs: [CypressCatalog.Spec], style: DiscoveredTest.Style, suiteID cypressSuiteID: String,
                                        name: String, sort: TestTreeSort,
                                        include: (DiscoveredTest) -> Bool) -> TestTreeNode? {
        let tests = specs.flatMap { $0.tests.map { $0.discovered(style: style) } }.filter(include)
        guard !tests.isEmpty else { return nil }
        let files = Set(tests.map(\.file))
        let common = commonFolder(Array(files))
        var root = Folder()
        for (file, fileTests) in Dictionary(grouping: tests, by: \.file) {
            var relative = file
            if !common.isEmpty, file.hasPrefix(common + "/") { relative = String(file.dropFirst(common.count + 1)) }
            var parts = relative.split(separator: "/").map(String.init)
            let name = parts.removeLast()
            root.insert(path: parts, file: FileEntry(path: file, name: name, tests: fileTests))
        }
        let children = root.nodes(prefix: cypressSuiteID, sort: sort, folder: common.isEmpty ? nil : common)
        return TestTreeNode(id: cypressSuiteID, name: name, kind: .suite, children: children,
                            file: nil, testCount: tests.count, folderPath: common.isEmpty ? nil : common)
    }

    static func commonFolder(_ files: [String]) -> String {
        guard var parts = files.first?.split(separator: "/").dropLast().map(String.init) else { return "" }
        for file in files.dropFirst() {
            let other = file.split(separator: "/").dropLast().map(String.init)
            var n = 0
            while n < parts.count, n < other.count, parts[n] == other[n] { n += 1 }
            parts = Array(parts.prefix(n))
        }
        return parts.joined(separator: "/")
    }

    private struct FileEntry {
        var path: String
        var name: String
        var tests: [DiscoveredTest]
    }

    private struct Folder {
        var folders: [String: Folder] = [:]
        var files: [FileEntry] = []

        mutating func insert(path: [String], file: FileEntry) {
            guard let first = path.first else { files.append(file); return }
            folders[first, default: Folder()].insert(path: Array(path.dropFirst()), file: file)
        }

        func nodes(prefix: String, sort: TestTreeSort, folder: String?) -> [TestTreeNode] {
            let dirNodes = folders.keys.sorted(by: Self.order).map { name -> TestTreeNode in
                let id = "\(prefix)/\(name)"
                let path = folder.map { "\($0)/\(name)" } ?? name
                let children = folders[name]!.nodes(prefix: id, sort: sort, folder: path)
                return TestTreeNode(id: id, name: name, kind: .directory, children: children,
                                    testCount: children.reduce(0) { $0 + $1.testCount }, folderPath: path)
            }
            let fileNodes = files.sorted { Self.order($0.name, $1.name) }.map { fileNode($0, prefix: prefix, sort: sort) }
            return dirNodes + fileNodes
        }

        private func fileNode(_ entry: FileEntry, prefix: String, sort: TestTreeSort) -> TestTreeNode {
            let id = "\(prefix)/\(entry.name)"
            var children: [TestTreeNode] = []

            // PHPUnit classes
            let classes = Dictionary(grouping: entry.tests.filter { $0.style == .phpunitMethod }, by: { $0.className ?? "" })
            for (className, tests) in classes.sorted(by: { $0.key < $1.key }) {
                let classID = "\(id)::\(className)"
                let leaves = sorted(tests, sort).map { leaf($0, prefix: classID) }
                children.append(TestTreeNode(id: classID, name: className.split(separator: "\\").last.map(String.init) ?? className,
                                             kind: .testClass, children: leaves, file: entry.path,
                                             line: tests.map(\.line).min(), testCount: leaves.count))
            }

            // Pest functions and Cypress tests, nested by describe()
            let pest = sorted(entry.tests.filter { $0.style != .phpunitMethod }, sort)
            children += describeNodes(pest, depth: 0, prefix: id, file: entry.path, sort: sort)

            return TestTreeNode(id: id, name: entry.name, kind: .file, children: children, file: entry.path,
                                line: 1, testCount: entry.tests.count)
        }

        private func describeNodes(_ tests: [DiscoveredTest], depth: Int, prefix: String, file: String,
                                   sort: TestTreeSort) -> [TestTreeNode] {
            var nodes: [TestTreeNode] = []
            var seenGroups: [String] = []
            for test in tests {
                if test.describePath.count > depth {
                    let name = test.describePath[depth]
                    if seenGroups.contains(name) { continue }
                    seenGroups.append(name)
                    let inGroup = tests.filter { $0.describePath.count > depth && $0.describePath[depth] == name }
                    let id = "\(prefix)/describe:\(name)"
                    let children = describeNodes(inGroup, depth: depth + 1, prefix: id, file: file, sort: sort)
                    nodes.append(TestTreeNode(id: id, name: name, kind: .describe, children: children, file: file,
                                              line: inGroup.map(\.line).min(), testCount: inGroup.count))
                } else {
                    nodes.append(leaf(test, prefix: prefix))
                }
            }
            return nodes
        }

        private func leaf(_ test: DiscoveredTest, prefix: String) -> TestTreeNode {
            TestTreeNode(id: "\(prefix)#\(test.id)", name: test.name, kind: .test, children: nil, test: test,
                         file: test.file, line: test.line, testCount: 1)
        }

        private func sorted(_ tests: [DiscoveredTest], _ sort: TestTreeSort) -> [DiscoveredTest] {
            switch sort {
            case .source: tests.sorted { ($0.line, $0.name) < ($1.line, $1.name) }
            case .name: tests.sorted { Self.order($0.name, $1.name) }
            }
        }

        static func order(_ a: String, _ b: String) -> Bool {
            a.localizedStandardCompare(b) == .orderedAscending
        }
    }
}
