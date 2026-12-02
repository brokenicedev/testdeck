import Foundation

/// A parsed `.env` file. Values are kept in memory only to evaluate the configuration;
/// anything shown or stored goes through `masked(_:)`.
public struct EnvFile: Sendable, Equatable {
    public var values: [String: String]

    public init(values: [String: String] = [:]) {
        self.values = values
    }

    public subscript(key: String) -> String? { values[key] }

    /// Parses dotenv syntax: `KEY=value`, `export KEY=value`, single/double quotes,
    /// `#` comments (inline only after whitespace for unquoted values).
    /// `${VAR}` references are left as written.
    public init(contents: String) {
        var result: [String: String] = [:]
        for raw in contents.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'" {
                value.removeFirst()
                if let end = value.firstIndex(of: quote) { value = String(value[..<end]) }
            } else if let hash = value.range(of: " #") {
                value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            result[key] = value
        }
        values = result
    }

    public static func load(_ url: URL) -> EnvFile? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return EnvFile(contents: text)
    }

    /// Keys whose values must never be shown, logged, exported or sent anywhere.
    public static func isSecret(_ key: String) -> Bool {
        let upper = key.uppercased()
        return ["PASSWORD", "SECRET", "KEY", "TOKEN", "PRIVATE", "DSN", "CREDENTIAL", "AUTH"].contains { upper.contains($0) }
    }

    /// Value safe for display: secrets become "••••" (or "(empty)").
    public static func masked(_ key: String, _ value: String?) -> String? {
        guard let value else { return nil }
        if isSecret(key) { return value.isEmpty ? "(empty)" : "••••••" }
        return value
    }
}
