import Foundation

/// Which tests reset or wipe the database (Laravel traits), found by reading the sources.
public struct DatabaseUsage: Sendable, Equatable {
    /// Traits that drop, migrate or truncate tables.
    public static let destructiveTraits = ["RefreshDatabase", "LazilyRefreshDatabase", "DatabaseMigrations", "DatabaseTruncation"]

    /// Relative file → destructive traits it uses.
    public var files: [String: Set<String>]
    /// Files that apply a trait to every test (tests/Pest.php, base *TestCase classes).
    public var globalFiles: [String: Set<String>]

    public init(files: [String: Set<String>] = [:], globalFiles: [String: Set<String>] = [:]) {
        self.files = files
        self.globalFiles = globalFiles
    }

    public var isEmpty: Bool { files.isEmpty && globalFiles.isEmpty }

    /// Traits that apply to the given test files (nil = every test).
    public func traits(forFiles scopeFiles: Set<String>?) -> (traits: [String], files: [String]) {
        var traits = Set<String>()
        var where_: [String] = []
        for (file, t) in globalFiles {
            traits.formUnion(t)
            where_.append(file)
        }
        for (file, t) in files where scopeFiles?.contains(file) ?? true {
            traits.formUnion(t)
            where_.append(file)
        }
        return (traits.sorted(), Array(Set(where_)).sorted())
    }
}

public enum DatabaseUsageScanner {
    /// Reads the test files of the catalog plus the files that configure every test:
    /// `tests/Pest.php` and base classes (`tests/**/…TestCase.php`). Read-only.
    public static func scan(root: URL, catalog: TestCatalog?) -> DatabaseUsage {
        var usage = DatabaseUsage()
        let testFiles = Set(catalog?.suites.flatMap(\.files) ?? [])
        for file in testFiles {
            let traits = traitsUsed(in: root.appendingPathComponent(file))
            if !traits.isEmpty { usage.files[file] = traits }
        }
        for file in globalCandidates(root: root) {
            let traits = traitsUsed(in: root.appendingPathComponent(file))
            if !traits.isEmpty { usage.globalFiles[file] = traits }
        }
        return usage
    }

    static func globalCandidates(root: URL) -> [String] {
        var result: [String] = []
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("tests/Pest.php").path) { result.append("tests/Pest.php") }
        if let e = FileManager.default.enumerator(atPath: root.appendingPathComponent("tests").path) {
            while let item = e.nextObject() as? String {
                if item.hasPrefix(".") || item.contains("/.") { continue }
                if item.hasSuffix("TestCase.php") { result.append("tests/\(item)") }
            }
        }
        return result
    }

    /// Destructive trait names used as identifiers in a file (comments and strings ignored).
    static func traitsUsed(in url: URL) -> Set<String> {
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return traitsUsed(inSource: source)
    }

    static func traitsUsed(inSource source: String) -> Set<String> {
        var found = Set<String>()
        for token in PHPLexer.tokenize(source) {
            guard let name = token.identifier else { continue }
            let last = name.split(separator: "\\").last.map(String.init) ?? name
            if DatabaseUsage.destructiveTraits.contains(last) { found.insert(last) }
        }
        return found
    }
}
