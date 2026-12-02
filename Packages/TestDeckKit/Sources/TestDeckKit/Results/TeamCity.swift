import Foundation

/// A TeamCity service message: `##teamcity[testFailed name='x' message='…']`.
/// PHPUnit and Pest write them with `--log-teamcity php://stderr`, one per line, while tests run.
public struct TeamCityMessage: Sendable, Equatable {
    public var name: String
    public var attributes: [String: String]

    public subscript(key: String) -> String? { attributes[key] }

    public static let prefix = "##teamcity["

    /// nil when the line is not a service message.
    public init?(line raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix(Self.prefix), line.hasSuffix("]") else { return nil }
        let body = Array(line.dropFirst(Self.prefix.count).dropLast())
        var i = 0
        func skipSpaces() { while i < body.count, body[i] == " " { i += 1 } }
        var nameChars: [Character] = []
        while i < body.count, body[i] != " " { nameChars.append(body[i]); i += 1 }
        guard !nameChars.isEmpty else { return nil }
        name = String(nameChars)
        attributes = [:]
        while true {
            skipSpaces()
            guard i < body.count else { break }
            var key: [Character] = []
            while i < body.count, body[i] != "=" { key.append(body[i]); i += 1 }
            guard i + 1 < body.count, body[i + 1] == "'" else { return nil }
            i += 2
            var value = ""
            var closed = false
            while i < body.count {
                let c = body[i]
                if c == "|", i + 1 < body.count {
                    let n = body[i + 1]
                    switch n {
                    case "'": value.append("'")
                    case "n": value.append("\n")
                    case "r": value.append("\r")
                    case "|": value.append("|")
                    case "[": value.append("[")
                    case "]": value.append("]")
                    case "0" where i + 6 < body.count && body[i + 2] == "x":
                        let hex = String(body[(i + 3)...(i + 6)])
                        if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) { value.unicodeScalars.append(scalar) }
                        i += 7
                        continue
                    default: value.append(n)
                    }
                    i += 2
                    continue
                }
                if c == "'" { closed = true; i += 1; break }
                value.append(c)
                i += 1
            }
            guard closed else { return nil }
            attributes[String(key).trimmingCharacters(in: .whitespaces)] = value
        }
    }
}

/// Splits stderr of a run into TeamCity lines, the JUnit XML document (written at the end with
/// `--log-junit php://stderr`) and everything else (real errors for the console).
public struct StructuredStderr: Sendable {
    public enum Item: Sendable, Equatable {
        case teamCity(TeamCityMessage)
        case plain(String)
    }

    /// XML documents written on stderr at the end of a test step (`--log-junit php://stderr`,
    /// `--coverage-clover php://stderr`), keyed by root element: "testsuites", "coverage".
    private var current: (root: String?, text: String)?
    private var documents: [String: String] = [:]

    public init() {}

    /// The JUnit report collected so far (for compatibility).
    public var junitXML: String { documents["testsuites"] ?? "" }

    /// Returns the collected JUnit document and clears it (one per test step).
    public mutating func takeJUnit() -> String { takeDocument("testsuites") }

    /// Returns the collected coverage document (Clover / Cobertura) and clears it.
    public mutating func takeCoverage() -> String { takeDocument("coverage") }

    private mutating func takeDocument(_ root: String) -> String {
        documents.removeValue(forKey: root) ?? ""
    }

    public mutating func consume(_ line: String) -> Item? {
        if var doc = current {
            doc.text += line + "\n"
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if doc.root == nil, trimmed.hasPrefix("<"), !trimmed.hasPrefix("<!") {
                let name = trimmed.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                doc.root = String(name)
            }
            if let root = doc.root, trimmed == "</\(root)>" || (trimmed.hasPrefix("<\(root)") && trimmed.hasSuffix("/>")) {
                documents[root] = doc.text
                current = nil
            } else {
                current = doc
            }
            return nil
        }
        if line.hasPrefix(TeamCityMessage.prefix), let message = TeamCityMessage(line: line) {
            return .teamCity(message)
        }
        if line.hasPrefix("<?xml") {
            current = (nil, line + "\n")
            return nil
        }
        return .plain(line)
    }
}
