import Foundation

/// A Cypress (Mocha) test found in a spec file.
public struct CypressTest: Sendable, Hashable, Identifiable, Codable {
    /// `<file>::<describe> > … > <title>`
    public var id: String
    public var title: String
    public var describePath: [String]
    public var file: String
    public var line: Int
    /// `it.skip` / `xit`, or inside a skipped describe.
    public var isSkipped: Bool
    /// `it.only` / `describe.only`.
    public var isOnly: Bool
    /// `it.each(table)('title %s')`: one result per row, titles built from the template.
    public var isEach: Bool = false
    /// `it.todo('…')` (Jest / Vitest).
    public var isTodo: Bool = false

    public init(title: String, describePath: [String], file: String, line: Int, isSkipped: Bool = false, isOnly: Bool = false) {
        self.title = title
        self.describePath = describePath
        self.file = file
        self.line = line
        self.isSkipped = isSkipped
        self.isOnly = isOnly
        id = file + "::" + (describePath + [title]).joined(separator: " > ")
    }

    /// The test as the Test Explorer tree shows it.
    public var discovered: DiscoveredTest { discovered(style: .cypress) }

    public func discovered(style: DiscoveredTest.Style) -> DiscoveredTest {
        DiscoveredTest(name: title, style: style, file: file, line: line, describePath: describePath,
                       hasDataset: isEach, isSkippedInSource: isSkipped, isTodo: isTodo)
    }

    /// Title as Mocha's reporters print it: describes and title joined by spaces.
    public var fullTitle: String { (describePath + [title]).joined(separator: " ") }
}

/// Static parser for `describe` / `context` / `it` / `specify` (with `.only` / `.skip`,
/// `xit`, `xdescribe`) whose title is a string literal. Never runs the spec. The Jest dialect
/// (Jest, Vitest) adds `test`, `fit` / `fdescribe`, `xtest`, `suite`, chained modifiers
/// (`.concurrent.skip`), `.todo`, `.each(table)('title %s')`, `.skipIf(cond)` / `.runIf(cond)`.
public enum CypressSpecParser {
    /// Playwright: `test('t')`, `test.describe('d')`, `test.skip` / `test.fixme` / `test.only`,
    /// `test.describe.serial` …; `test.step`, hooks and `test.use` are not tests.
    public enum Dialect: Sendable { case mocha, jest, playwright }

    private static func suites(_ d: Dialect) -> Set<String> {
        switch d {
        case .mocha: ["describe", "context", "xdescribe", "xcontext"]
        case .jest: ["describe", "xdescribe", "fdescribe", "suite"]
        case .playwright: []
        }
    }

    private static func tests(_ d: Dialect) -> Set<String> {
        switch d {
        case .mocha: ["it", "specify", "xit", "xspecify"]
        case .jest: ["it", "test", "xit", "xtest", "fit", "bench"]
        case .playwright: ["test"]
        }
    }

    /// `test.<modifier>(…)` calls with a string first argument that are not tests.
    private static let playwrightNotTests: Set<String> = ["step", "beforeEach", "afterEach", "beforeAll", "afterAll", "use",
                                                         "extend", "info", "setTimeout", "slow", "expect", "configure", "fail"]

    /// Modifiers followed by their own arguments before the title: `.each([...])('t')`.
    private static let calledModifiers: Set<String> = ["each", "skipIf", "runIf", "for"]

    public static func parse(_ source: String, file: String, dialect: Dialect = .mocha) -> [CypressTest] {
        let suites = suites(dialect), tests = tests(dialect)
        let chars = Array(source)
        var result: [CypressTest] = []
        struct Frame { var title: String; var depth: Int; var skipped: Bool; var only: Bool }
        var frames: [Frame] = []
        var pending: Frame?
        var depth = 0
        var line = 1
        var i = 0
        func isIdent(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }

        while i < chars.count {
            let c = chars[i]
            if c == "\n" { line += 1; i += 1; continue }
            // Comments
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" { line += 1 }
                    i += 1
                }
                i += 2
                continue
            }
            // Strings
            if c == "\"" || c == "'" || c == "`" {
                var j = i + 1
                while j < chars.count, chars[j] != c {
                    if chars[j] == "\\" { j += 1 }
                    if j < chars.count, chars[j] == "\n" { line += 1 }
                    j += 1
                }
                i = j + 1
                continue
            }
            if c == "{" {
                depth += 1
                if var p = pending { p.depth = depth; frames.append(p); pending = nil }
                i += 1
                continue
            }
            if c == "}" {
                if let last = frames.last, last.depth == depth { frames.removeLast() }
                depth -= 1
                i += 1
                continue
            }
            // Identifiers: describe / it …
            if isIdent(c), i == 0 || (!isIdent(chars[i - 1]) && chars[i - 1] != ".") {
                var j = i
                while j < chars.count, isIdent(chars[j]) { j += 1 }
                let word = String(chars[i..<j])
                guard suites.contains(word) || tests.contains(word) else { i = j; continue }
                // Modifiers, possibly chained (`.concurrent.skip`) and called (`.each(table)`).
                var modifiers: [String] = []
                var malformed = false
                while j < chars.count, chars[j] == "." {
                    var k = j + 1
                    while k < chars.count, isIdent(chars[k]) { k += 1 }
                    let modifier = String(chars[(j + 1)..<k])
                    modifiers.append(modifier)
                    j = k
                    if calledModifiers.contains(modifier) {
                        guard j < chars.count, chars[j] == "(", let close = closingParen(chars, from: j, line: &line) else { malformed = true; break }
                        j = close + 1
                    }
                }
                if malformed { i = j; continue }
                while j < chars.count, chars[j] == " " { j += 1 }
                guard j < chars.count, chars[j] == "(" else { i = j; continue }
                j += 1
                while j < chars.count, chars[j] == " " || chars[j] == "\n" { if chars[j] == "\n" { line += 1 }; j += 1 }
                // `title ${n}` (a test in a loop): a template, like .each (not in Cypress's dialect).
                var interpolated = false
                var literal = JSSource.stringLiteral(chars, at: j)
                if literal == nil, dialect != .mocha, let raw = JSSource.templateLiteral(chars, at: j) {
                    literal = raw
                    interpolated = true
                }
                guard let (title, end) = literal else { i = j; continue }
                var isSuite = suites.contains(word)
                if dialect == .playwright {
                    if modifiers.first == "describe" {
                        isSuite = true
                        modifiers.removeFirst()
                        if modifiers.contains("configure") { i = end; continue }
                    } else if modifiers.contains(where: playwrightNotTests.contains) {
                        i = end
                        continue
                    }
                }
                let todo = modifiers.contains("todo") || modifiers.contains("fixme")
                let skipped = word.hasPrefix("x") || modifiers.contains("skip") || todo || frames.contains { $0.skipped }
                let only = modifiers.contains("only") || word.hasPrefix("f")
                if isSuite {
                    pending = Frame(title: title, depth: 0, skipped: skipped, only: only || frames.contains { $0.only })
                } else {
                    var test = CypressTest(title: title, describePath: frames.map(\.title), file: file, line: line,
                                           isSkipped: skipped, isOnly: only || frames.contains { $0.only })
                    test.isEach = modifiers.contains("each") || modifiers.contains("for") || interpolated
                    test.isTodo = todo
                    result.append(test)
                }
                i = end
                continue
            }
            i += 1
        }
        return result
    }
}

extension CypressSpecParser {
    /// Index of the `)` closing the `(` at `open`, skipping strings and comments.
    static func closingParen(_ chars: [Character], from open: Int, line: inout Int) -> Int? {
        var depth = 0, i = open
        while i < chars.count {
            let c = chars[i]
            if c == "\n" { line += 1 }
            if c == "\"" || c == "'" || c == "`" {
                var j = i + 1
                while j < chars.count, chars[j] != c {
                    if chars[j] == "\\" { j += 1 }
                    if j < chars.count, chars[j] == "\n" { line += 1 }
                    j += 1
                }
                i = j + 1
                continue
            }
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            if c == ")" || c == "]" || c == "}" {
                depth -= 1
                if depth == 0 { return c == ")" ? i : nil }
            }
            i += 1
        }
        return nil
    }
}

/// The Cypress specs of a project.
public struct CypressCatalog: Sendable, Equatable {
    public struct Spec: Sendable, Equatable, Identifiable {
        public var file: String
        public var tests: [CypressTest]
        public var id: String { file }
    }

    public var config: CypressConfig
    public var specs: [Spec]
    /// Spec / support files that call commands resetting the app's database.
    public var databaseResetFiles: [String]

    public var testCount: Int { specs.reduce(0) { $0 + $1.tests.count } }

    /// Finds the specs of `config` under `root` and parses them. Read-only.
    public static func discover(root: URL, config: CypressConfig) -> CypressCatalog {
        let fm = FileManager.default
        let globs = config.specPatterns.map(Glob.init)
        let excludes = config.excludeSpecPatterns.map(Glob.init)
        var files = Set<String>()
        for glob in globs {
            let base = glob.base
            // Relative paths from the enumerator: correct even when the folder is a symlink
            // (spec folders inside a vendor/ package).
            guard let e = fm.enumerator(atPath: root.appendingPathComponent(base).path) else { continue }
            while let item = e.nextObject() as? String {
                let name = (item as NSString).lastPathComponent
                if name == "node_modules" || name.hasPrefix(".") {
                    if e.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { e.skipDescendants() }
                    continue
                }
                guard e.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
                let relative = base.isEmpty ? item : base + "/" + item
                guard glob.matches(relative) else { continue }
                if excludes.contains(where: { $0.matches(relative) || $0.matches(name) }) { continue }
                files.insert(relative)
            }
        }
        var specs: [Spec] = []
        var resets: [String] = []
        for file in files.sorted() {
            guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { continue }
            specs.append(Spec(file: file, tests: CypressSpecParser.parse(text, file: file)))
            if resetsDatabase(text) { resets.append(file) }
        }
        if let support = config.supportFile,
           let text = try? String(contentsOf: root.appendingPathComponent(JSSource.normalize(support)), encoding: .utf8),
           resetsDatabase(text) {
            resets.append(JSSource.normalize(support))
        }
        return CypressCatalog(config: config, specs: specs, databaseResetFiles: resets)
    }

    /// Calls that wipe or rewrite the database of the app under test.
    static let resetMarkers = ["migrateSeedDatabase", "refreshDatabase", "migrate:fresh", "migrate:refresh",
                               "db:seed", "db:wipe", "cy.artisan(", "cy.php(", "truncate("]

    static func resetsDatabase(_ text: String) -> Bool {
        resetMarkers.contains { text.contains($0) }
    }
}
