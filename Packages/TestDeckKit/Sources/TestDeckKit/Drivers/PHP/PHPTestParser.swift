import Foundation

/// Static discovery of PHP tests from source, without running PHP.
/// Limits (documented in FRAMEWORK_DRIVERS.md): tests generated dynamically, inherited test
/// methods from abstract parents in other files, and data set *names* are only known after
/// running the framework (runtime discovery, opt-in).
enum PHPTestParser {
    // MARK: PHPUnit classes

    static func phpunitTests(in source: String, file: String) -> [DiscoveredTest] {
        let t = PHPLexer.tokenize(source)
        var tests: [DiscoveredTest] = []
        var namespace = ""
        var depth = 0
        var classStack: [(name: String, depth: Int, isTestClass: Bool)] = []
        var attributes: [(name: String, args: [String])] = []
        var doc: String?
        var modifiers: Set<String> = []
        var classIsAbstract = false
        var i = 0

        func reset() {
            attributes.removeAll(); doc = nil; modifiers.removeAll(); classIsAbstract = false
        }

        while i < t.count {
            let tok = t[i]
            switch tok.kind {
            case .identifier(let word):
                let lower = word.lowercased()
                let prev = i > 0 ? t[i - 1] : nil
                if lower == "namespace", depth == 0, let name = t[safe: i + 1]?.identifier {
                    namespace = name
                    i += 2; continue
                }
                if ["abstract", "final", "readonly", "public", "protected", "private", "static"].contains(lower) {
                    modifiers.insert(lower)
                    if lower == "abstract" { classIsAbstract = true }
                }
                if lower == "class", prev?.isPunct("::") != true, prev?.identifier?.lowercased() != "new",
                   let name = t[safe: i + 1]?.identifier {
                    var parent: String?
                    var j = i + 2
                    if t[safe: j]?.identifier?.lowercased() == "extends" { parent = t[safe: j + 1]?.identifier; j += 2 }
                    while j < t.count, !t[j].isPunct("{") { j += 1 }
                    let looksLikeTest = !classIsAbstract
                        && (name.hasSuffix("Test") || (parent.map { $0.hasSuffix("TestCase") || $0.hasSuffix("Test") } ?? false))
                    let fqcn = namespace.isEmpty ? name : "\(namespace)\\\(name)"
                    classStack.append((fqcn, depth + 1, looksLikeTest))
                    depth += 1
                    reset()
                    i = j + 1; continue
                }
                if lower == "function", let current = classStack.last, depth == current.depth {
                    var j = i + 1
                    if t[safe: j]?.isPunct("&") == true { j += 1 }
                    if let name = t[safe: j]?.identifier, current.isTestClass,
                       !modifiers.contains("private"), !modifiers.contains("protected"), !modifiers.contains("static") {
                        let attrNames = attributes.map { $0.name.split(separator: "\\").last.map(String.init) ?? $0.name }
                        let docText = doc ?? ""
                        let isTest = name.hasPrefix("test") || attrNames.contains("Test") || docText.contains("@test")
                        if isTest {
                            let groups = attributes.filter { ($0.name.split(separator: "\\").last.map(String.init) ?? $0.name) == "Group" }
                                .flatMap(\.args) + annotations("group", in: docText)
                            let hasDataset = attrNames.contains { ["DataProvider", "DataProviderExternal", "TestWith", "TestWithJson"].contains($0) }
                                || docText.contains("@dataProvider") || docText.contains("@testWith")
                            tests.append(DiscoveredTest(name: name, style: .phpunitMethod, file: file, line: t[j].line,
                                                        className: current.name, groups: groups, hasDataset: hasDataset))
                        }
                    }
                    reset()
                }
            case .docComment(let text):
                doc = text
            case .punct("#["):
                // Attribute group: #[Name(args), Other]
                var j = i + 1
                var bracket = 1, paren = 0
                var current: (name: String, args: [String])?
                while j < t.count, bracket > 0 {
                    let a = t[j]
                    if a.isPunct("[") { bracket += 1 }
                    else if a.isPunct("]") { bracket -= 1; if bracket == 0 { break } }
                    else if a.isPunct("(") { paren += 1 }
                    else if a.isPunct(")") { paren -= 1 }
                    else if let name = a.identifier, paren == 0, bracket == 1 {
                        if let c = current { attributes.append(c) }
                        current = (name, [])
                    } else if let s = a.string, paren == 1 { current?.args.append(s) }
                    j += 1
                }
                if let c = current { attributes.append(c) }
                i = j + 1; continue
            case .punct("{"):
                depth += 1
                reset()
            case .punct("}"):
                depth -= 1
                if let last = classStack.last, depth < last.depth { classStack.removeLast() }
                reset()
            case .punct(";"):
                reset()
            default:
                break
            }
            i += 1
        }
        return tests
    }

    // MARK: Pest functions

    static func pestTests(in source: String, file: String) -> [DiscoveredTest] {
        let t = PHPLexer.tokenize(source)
        var tests: [DiscoveredTest] = []
        var depth = 0
        var describes: [(name: String, depth: Int)] = []
        var pendingDescribe: String?
        /// `describe('x', fn () => it(...))`: name and index of the closing parenthesis.
        var arrowDescribes: [(name: String, close: Int)] = []
        var i = 0

        while i < t.count {
            let tok = t[i]
            if tok.isPunct("{") {
                depth += 1
                if let name = pendingDescribe { describes.append((name, depth)); pendingDescribe = nil }
            } else if tok.isPunct("}") {
                if let last = describes.last, last.depth == depth { describes.removeLast() }
                depth -= 1
            } else if let word = tok.identifier, ["test", "it", "describe", "arch", "todo"].contains(word),
                      t[safe: i + 1]?.isPunct("(") == true, isStatementStart(t, i) || isArrowBody(t, i) {
                arrowDescribes.removeAll { $0.close < i }
                let description = t[safe: i + 2]?.string
                let close = matchingParen(t, from: i + 1)
                let chain = chainCalls(t, after: close)
                if word == "describe" {
                    // Only block closures open a scope; `fn () => …` describes have no braces.
                    let hasBlock = t[(i + 1)...close].contains { $0.isPunct("{") }
                    if let description, hasBlock { pendingDescribe = description }
                    if let description, !hasBlock { arrowDescribes.append((description, close)) }
                } else if word == "arch" || description != nil {
                    let name: String
                    switch word {
                    case "it": name = "it \(description ?? "")"
                    case "arch": name = description.map { "arch \($0)" } ?? "arch"
                    default: name = description ?? ""
                    }
                    let groups = chain.filter { $0.method == "group" }.flatMap(\.args)
                    tests.append(DiscoveredTest(
                        name: name, style: .pestFunction, file: file, line: tok.line,
                        describePath: describes.map(\.name) + arrowDescribes.map(\.name), groups: groups,
                        hasDataset: chain.contains { $0.method == "with" },
                        isSkippedInSource: chain.contains { $0.method == "skip" },
                        isTodo: word == "todo" || chain.contains { $0.method == "todo" }))
                }
            }
            i += 1
        }
        return tests
    }

    // MARK: Helpers

    /// True when the call starts a statement (not `$x->it(`, `Foo::test(`, `function test(`).
    private static func isStatementStart(_ t: [PHPToken], _ i: Int) -> Bool {
        guard i > 0 else { return true }
        let prev = t[i - 1]
        if prev.isPunct(";") || prev.isPunct("{") || prev.isPunct("}") { return true }
        return false
    }

    /// `fn () => it(...)`
    private static func isArrowBody(_ t: [PHPToken], _ i: Int) -> Bool {
        i >= 4 && t[i - 1].isPunct("=>") && t[i - 2].isPunct(")") && t[i - 3].isPunct("(")
            && t[i - 4].identifier?.lowercased() == "fn"
    }

    private static func matchingParen(_ t: [PHPToken], from open: Int) -> Int {
        var level = 0
        var j = open
        while j < t.count {
            if t[j].isPunct("(") { level += 1 }
            if t[j].isPunct(")") { level -= 1; if level == 0 { return j } }
            j += 1
        }
        return t.count - 1
    }

    /// `->with(...)->group('a')->skip()` after a call: method names and their string arguments.
    private static func chainCalls(_ t: [PHPToken], after close: Int) -> [(method: String, args: [String])] {
        var calls: [(String, [String])] = []
        var j = close + 1
        while j + 1 < t.count, t[j].isPunct("->"), let method = t[j + 1].identifier {
            var args: [String] = []
            j += 2
            if t[safe: j]?.isPunct("(") == true {
                let end = matchingParen(t, from: j)
                args = t[(j + 1)..<end].compactMap(\.string)
                j = end + 1
            }
            calls.append((method, args))
        }
        return calls
    }

    /// Values of `@name value` docblock annotations.
    private static func annotations(_ name: String, in doc: String) -> [String] {
        doc.components(separatedBy: .newlines).compactMap { line in
            guard let r = line.range(of: "@\(name) ") else { return nil }
            return line[r.upperBound...].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
