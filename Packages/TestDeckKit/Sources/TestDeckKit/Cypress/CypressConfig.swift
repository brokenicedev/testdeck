import Foundation

/// What TestDeck reads from cypress.config.{js,ts,mjs,cjs} (or legacy cypress.json) **without
/// executing it**: string literals of the known keys. Values computed in code are not seen;
/// Cypress defaults apply then.
public struct CypressConfig: Sendable, Equatable {
    /// Relative path of the config file.
    public var file: String
    /// E2E spec globs (relative to the project root).
    public var specPatterns: [String]
    public var excludeSpecPatterns: [String]
    public var baseUrl: String?
    public var supportFile: String?
    public var screenshotsFolder: String
    public var videosFolder: String
    /// `video: true` (off by default since Cypress 13).
    public var video: Bool
    /// `retries` when it is a plain number.
    public var retries: Int?
    /// Keys found with a value TestDeck cannot read statically (computed, imported…).
    public var unreadableKeys: [String]

    public static let defaultSpecPattern = "cypress/e2e/**/*.cy.{js,jsx,ts,tsx}"

    public static func defaults(file: String) -> CypressConfig {
        CypressConfig(file: file, specPatterns: [defaultSpecPattern], excludeSpecPatterns: ["*.hot-update.js"],
                      baseUrl: nil, supportFile: nil, screenshotsFolder: "cypress/screenshots",
                      videosFolder: "cypress/videos", video: false, retries: nil, unreadableKeys: [])
    }

    /// Reads the config of `root`, nil when there is none.
    public static func load(root: URL) -> CypressConfig? {
        for name in ["cypress.config.ts", "cypress.config.js", "cypress.config.mjs", "cypress.config.cjs", "cypress.json"] {
            let url = root.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            return parse(text, file: name)
        }
        return nil
    }

    public static func parse(_ text: String, file: String) -> CypressConfig {
        var config = defaults(file: file)
        let source = JSSource.stripComments(text)
        // E2E keys may sit at the top level (legacy) or in the `e2e: { … }` block: the e2e
        // block wins when both exist.
        let e2e = JSSource.block(after: "e2e", in: source)
        func value(_ key: String) -> JSValue? {
            if let e2e, let v = JSSource.value(of: key, in: e2e) { return v }
            return JSSource.value(of: key, in: source, topLevelOnly: true)
        }
        switch value("specPattern") {
        case .string(let s)?: config.specPatterns = [s]
        case .strings(let list)?: config.specPatterns = list
        case .other?: config.unreadableKeys.append("specPattern")
        default: break
        }
        switch value("excludeSpecPattern") {
        case .string(let s)?: config.excludeSpecPatterns = [s]
        case .strings(let list)?: config.excludeSpecPatterns = list
        case .other?: config.unreadableKeys.append("excludeSpecPattern")
        default: break
        }
        for (key, assign) in [("baseUrl", { (s: String) in config.baseUrl = s }),
                              ("supportFile", { config.supportFile = $0 }),
                              ("screenshotsFolder", { config.screenshotsFolder = JSSource.normalize($0) }),
                              ("videosFolder", { config.videosFolder = JSSource.normalize($0) })] {
            switch value(key) {
            case .string(let s)?: assign(s)
            case .other?: config.unreadableKeys.append(key)
            default: break
            }
        }
        if case .literal(let v)? = value("video") { config.video = v == "true" }
        if case .literal(let v)? = value("retries") { config.retries = Int(v) }
        config.specPatterns = config.specPatterns.map(JSSource.normalize)
        return config
    }
}

enum JSValue: Equatable {
    case string(String)
    case strings([String])
    /// true / false / numbers.
    case literal(String)
    case other
}

/// Tiny helpers to read literals from JavaScript / JSON source without running it.
enum JSSource {
    static func normalize(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        return p
    }

    /// Removes // and /* */ comments, keeping strings intact and line breaks in place.
    static func stripComments(_ text: String) -> String {
        var out = ""
        var chars = Array(text)
        var i = 0
        var quote: Character?
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                out.append(c)
                if c == "\\", i + 1 < chars.count { out.append(chars[i + 1]); i += 2; continue }
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "\"" || c == "'" || c == "`" { quote = c; out.append(c); i += 1; continue }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        chars = []
        return out
    }

    /// Content of the `{ … }` object assigned to `key` (`key: {` or `"key": {`).
    static func block(after key: String, in text: String) -> String? {
        let chars = Array(text)
        guard let start = keyPosition(key, in: chars, topLevelOnly: false) else { return nil }
        var i = start
        while i < chars.count, chars[i] == " " || chars[i] == "\t" || chars[i] == "\n" { i += 1 }
        guard i < chars.count, chars[i] == "{" else { return nil }
        var depth = 0
        var quote: Character?
        var j = i
        while j < chars.count {
            let c = chars[j]
            if let q = quote {
                if c == "\\" { j += 2; continue }
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" || c == "`" {
                quote = c
            } else if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return String(chars[(i + 1)..<j]) }
            }
            j += 1
        }
        return nil
    }

    /// Value of `key`: a string, an array of strings, a bare literal, or `.other`.
    static func value(of key: String, in text: String, topLevelOnly: Bool = false) -> JSValue? {
        let chars = Array(text)
        guard var i = keyPosition(key, in: chars, topLevelOnly: topLevelOnly) else { return nil }
        while i < chars.count, chars[i] == " " || chars[i] == "\t" || chars[i] == "\n" { i += 1 }
        guard i < chars.count else { return nil }
        if let (s, _) = stringLiteral(chars, at: i) { return .string(s) }
        if chars[i] == "[" {
            var list: [String] = []
            var j = i + 1
            while j < chars.count {
                let c = chars[j]
                if c == "]" { return .strings(list) }
                if let (s, end) = stringLiteral(chars, at: j) { list.append(s); j = end; continue }
                if c == "," || c == " " || c == "\n" || c == "\t" { j += 1; continue }
                return .other
            }
            return .other
        }
        var j = i
        var literal = ""
        while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "." { literal.append(chars[j]); j += 1 }
        if literal == "true" || literal == "false" || Double(literal) != nil { return .literal(literal) }
        return .other
    }

    /// A '…' "…" or `…` (without ${}) literal starting at `i`: its value and the index after it.
    static func stringLiteral(_ chars: [Character], at i: Int) -> (String, Int)? {
        guard i < chars.count, chars[i] == "\"" || chars[i] == "'" || chars[i] == "`" else { return nil }
        let q = chars[i]
        var s = ""
        var j = i + 1
        while j < chars.count {
            let c = chars[j]
            if c == "\\", j + 1 < chars.count { s.append(chars[j + 1]); j += 2; continue }
            if c == q { return q == "`" && s.contains("${") ? nil : (s, j + 1) }
            s.append(c)
            j += 1
        }
        return nil
    }

    /// A backtick literal with `${…}` kept as written (`double ${n}`).
    static func templateLiteral(_ chars: [Character], at i: Int) -> (String, Int)? {
        guard i < chars.count, chars[i] == "`" else { return nil }
        var s = ""
        var j = i + 1
        var depth = 0
        while j < chars.count {
            let c = chars[j]
            if c == "\\", j + 1 < chars.count { s.append(chars[j + 1]); j += 2; continue }
            if c == "$", j + 1 < chars.count, chars[j + 1] == "{" { depth += 1; s += "${"; j += 2; continue }
            if c == "}", depth > 0 { depth -= 1 }
            if c == "`", depth == 0 { return (s, j + 1) }
            s.append(c)
            j += 1
        }
        return nil
    }

    /// Index just after `key:` (key bare or quoted). `topLevelOnly`: only at object depth ≤ 2
    /// (`module.exports = defineConfig({ key: … })`), so nested blocks are not matched.
    private static func keyPosition(_ key: String, in chars: [Character], topLevelOnly: Bool) -> Int? {
        var depth = 0
        var quote: Character?
        var i = 0
        let k = Array(key)
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == "\\" { i += 2; continue }
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "{" || c == "(" || c == "[" { depth += 1 }
            if c == "}" || c == ")" || c == "]" { depth -= 1 }
            // Key, bare or quoted, preceded by a non-identifier character.
            var start = i
            var quoted: Character?
            if c == "\"" || c == "'" { quoted = c; start = i + 1 }
            let prev: Character = i > 0 ? chars[i - 1] : " "
            let boundary = !(prev.isLetter || prev.isNumber || prev == "_" || prev == "$" || prev == ".")
            if boundary, start + k.count <= chars.count, Array(chars[start..<(start + k.count)]) == k {
                var j = start + k.count
                if let q = quoted { guard j < chars.count, chars[j] == q else { if c == "\"" || c == "'" { quote = c }; i += 1; continue }; j += 1 }
                let after: Character = j < chars.count ? chars[j] : " "
                if !(after.isLetter || after.isNumber || after == "_") {
                    while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
                    if j < chars.count, chars[j] == ":", !topLevelOnly || depth <= 2 { return j + 1 }
                }
            }
            if c == "\"" || c == "'" || c == "`" { quote = c }
            i += 1
        }
        return nil
    }
}
