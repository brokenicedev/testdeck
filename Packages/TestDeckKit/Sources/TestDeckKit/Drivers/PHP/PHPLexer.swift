import Foundation

/// Just enough PHP tokenization for static test discovery: identifiers (with namespaces),
/// strings, docblocks, attributes and punctuation, with line numbers. Comments, variables,
/// numbers and inline HTML are skipped. It never evaluates code.
struct PHPToken: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case identifier(String)   // also namespaced names: Foo\Bar
        case string(String)       // unescaped content of '…' / "…" (no interpolation)
        case docComment(String)   // /** … */
        case punct(String)        // ( ) { } [ ] ; , -> :: => #[ and single characters
        case variable             // $name
    }

    var kind: Kind
    var line: Int

    var identifier: String? { if case .identifier(let s) = kind { s } else { nil } }
    var string: String? { if case .string(let s) = kind { s } else { nil } }
    func isPunct(_ p: String) -> Bool { kind == .punct(p) }
}

enum PHPLexer {
    static func tokenize(_ source: String) -> [PHPToken] {
        let chars = Array(source.utf8)
        var tokens: [PHPToken] = []
        var i = 0
        var line = 1
        let n = chars.count

        // Start after the opening tag; files without it are treated as all-PHP.
        if let open = source.range(of: "<?php") {
            let prefix = source[..<open.upperBound]
            i = prefix.utf8.count
            line += prefix.filter { $0 == "\n" }.count
        }

        func peek(_ o: Int = 0) -> UInt8 { i + o < n ? chars[i + o] : 0 }
        func isIdentStart(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 0x80 }
        func isIdentPart(_ c: UInt8) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
        func text(_ a: Int, _ b: Int) -> String { String(decoding: chars[a..<b], as: UTF8.self) }

        while i < n {
            let c = chars[i]
            switch c {
            case 10:
                line += 1; i += 1
            case 9, 13, 32:
                i += 1
            case UInt8(ascii: "/") where peek(1) == UInt8(ascii: "/"):
                while i < n && chars[i] != 10 { i += 1 }
            case UInt8(ascii: "#") where peek(1) == UInt8(ascii: "["):
                tokens.append(PHPToken(kind: .punct("#["), line: line)); i += 2
            case UInt8(ascii: "#"):
                while i < n && chars[i] != 10 { i += 1 }
            case UInt8(ascii: "/") where peek(1) == UInt8(ascii: "*"):
                let start = i, startLine = line
                let isDoc = peek(2) == UInt8(ascii: "*") && peek(3) != UInt8(ascii: "/")
                i += 2
                while i < n && !(chars[i] == UInt8(ascii: "*") && peek(1) == UInt8(ascii: "/")) {
                    if chars[i] == 10 { line += 1 }
                    i += 1
                }
                i = min(i + 2, n)
                if isDoc { tokens.append(PHPToken(kind: .docComment(text(start, i)), line: startLine)) }
            case UInt8(ascii: "'"), UInt8(ascii: "\""):
                let quote = c, startLine = line
                var bytes: [UInt8] = []
                i += 1
                while i < n && chars[i] != quote {
                    if chars[i] == UInt8(ascii: "\\"), i + 1 < n {
                        let next = chars[i + 1]
                        if next == quote || next == UInt8(ascii: "\\") { bytes.append(next); i += 2; continue }
                        if quote == UInt8(ascii: "\""), next == UInt8(ascii: "n") { bytes.append(10); i += 2; continue }
                    }
                    if chars[i] == 10 { line += 1 }
                    bytes.append(chars[i]); i += 1
                }
                i += 1
                tokens.append(PHPToken(kind: .string(String(decoding: bytes, as: UTF8.self)), line: startLine))
            case UInt8(ascii: "<") where peek(1) == UInt8(ascii: "<") && peek(2) == UInt8(ascii: "<"):
                // Heredoc / nowdoc: <<<ID … ID   or   <<<'ID' … ID
                i += 3
                while peek() == 32 { i += 1 }
                let quoted = peek() == UInt8(ascii: "'") || peek() == UInt8(ascii: "\"")
                if quoted { i += 1 }
                let idStart = i
                while i < n && isIdentPart(chars[i]) { i += 1 }
                let id = text(idStart, i)
                if quoted { i += 1 }
                let startLine = line
                var body: [String] = []
                while i < n {
                    while i < n && chars[i] != 10 { i += 1 }
                    if i < n { line += 1; i += 1 }
                    let lineStart = i
                    while i < n && (chars[i] == 32 || chars[i] == 9) { i += 1 }
                    if !id.isEmpty, text(i, min(i + id.utf8.count, n)) == id,
                       !isIdentPart(i + id.utf8.count < n ? chars[i + id.utf8.count] : 0) {
                        i += id.utf8.count
                        break
                    }
                    var e = lineStart
                    while e < n && chars[e] != 10 { e += 1 }
                    body.append(text(lineStart, e))
                    i = lineStart
                }
                tokens.append(PHPToken(kind: .string(body.joined(separator: "\n")), line: startLine))
            case UInt8(ascii: "$") where isIdentStart(peek(1)):
                i += 1
                while i < n && isIdentPart(chars[i]) { i += 1 }
                tokens.append(PHPToken(kind: .variable, line: line))
            case _ where isIdentStart(c) || (c == UInt8(ascii: "\\") && isIdentStart(peek(1))):
                let start = i
                i += 1
                while i < n && (isIdentPart(chars[i]) || (chars[i] == UInt8(ascii: "\\") && isIdentStart(peek(1)))) { i += 1 }
                tokens.append(PHPToken(kind: .identifier(text(start, i)), line: line))
            case _ where c >= 48 && c <= 57:
                while i < n && (isIdentPart(chars[i]) || chars[i] == UInt8(ascii: ".")) { i += 1 }
            case UInt8(ascii: "?") where peek(1) == UInt8(ascii: ">"):
                // Closing tag: skip inline HTML until the next opening tag.
                i += 2
                while i < n && !(chars[i] == UInt8(ascii: "<") && peek(1) == UInt8(ascii: "?")) {
                    if chars[i] == 10 { line += 1 }
                    i += 1
                }
                if i < n { i += 2; if text(i, min(i + 3, n)) == "php" { i += 3 } }
            default:
                let two = i + 1 < n ? text(i, i + 2) : ""
                if ["->", "::", "=>"].contains(two) {
                    tokens.append(PHPToken(kind: .punct(two), line: line)); i += 2
                } else if two == "?-" && peek(2) == UInt8(ascii: ">") {
                    tokens.append(PHPToken(kind: .punct("->"), line: line)); i += 3
                } else {
                    tokens.append(PHPToken(kind: .punct(String(UnicodeScalar(c))), line: line)); i += 1
                }
            }
        }
        return tokens
    }
}
