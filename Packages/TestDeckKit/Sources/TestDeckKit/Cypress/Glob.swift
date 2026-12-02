import Foundation

/// Minimatch-style globs as Cypress uses them: `**` (any folders), `*`, `?`, `{a,b}`.
public struct Glob: Sendable, Equatable {
    public let pattern: String
    private let regex: NSRegularExpression?

    public init(_ pattern: String) {
        self.pattern = pattern
        regex = try? NSRegularExpression(pattern: "^" + Self.regex(for: pattern) + "$")
    }

    public static func == (a: Glob, b: Glob) -> Bool { a.pattern == b.pattern }

    public func matches(_ path: String) -> Bool {
        guard let regex else { return false }
        return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    /// Folder before the first wildcard ("vendor/x/tests/**/*.cy.js" → "vendor/x/tests").
    public var base: String {
        var parts: [String] = []
        for part in pattern.split(separator: "/", omittingEmptySubsequences: false) {
            if part.contains(where: { "*?{[".contains($0) }) { break }
            parts.append(String(part))
        }
        if parts.count == pattern.split(separator: "/", omittingEmptySubsequences: false).count { parts.removeLast() }
        return parts.joined(separator: "/")
    }

    static func regex(for glob: String) -> String {
        var out = ""
        let chars = Array(glob)
        var i = 0
        var braces = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*":
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    // "**/" = zero or more folders; "**" at the end = anything.
                    if i + 2 < chars.count, chars[i + 2] == "/" { out += "(?:.*/)?"; i += 3 } else { out += ".*"; i += 2 }
                    continue
                }
                out += "[^/]*"
            case "?": out += "[^/]"
            case "{": out += "(?:"; braces += 1
            case "}" where braces > 0: out += ")"; braces -= 1
            case "," where braces > 0: out += "|"
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        return out
    }
}
