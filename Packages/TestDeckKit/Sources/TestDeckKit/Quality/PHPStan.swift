import Foundation

/// An error PHPStan reports at a line of a file.
public struct StaticIssue: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// Relative to the project root (or the config file, for an unmatched ignore pattern).
    public var path: String
    public var line: Int?
    public var message: String
    /// "argument.type", "method.notFound"… nil before PHPStan 1.11.
    public var identifier: String?
    public var tip: String?
    /// False for errors a baseline or ignoreErrors cannot hide (syntax errors).
    public var ignorable: Bool
    /// Not in the previous analysis. nil when there is nothing to compare with.
    public var isNew: Bool?

    public init(path: String, line: Int?, message: String, identifier: String? = nil, tip: String? = nil,
                ignorable: Bool = true, isNew: Bool? = nil) {
        self.path = path
        self.line = line
        self.message = message
        self.identifier = identifier
        self.tip = tip
        self.ignorable = ignorable
        self.isNew = isNew
    }

    public var id: String { "\(path):\(line ?? 0):\(identifier ?? ""):\(message)" }

    /// Identity across runs: lines move when code is added above, so they are left out.
    public var matchKey: String { "\(path)\n\(identifier ?? "")\n\(message)" }
}

/// Result of one PHPStan analysis.
public struct PHPStanReport: Codable, Sendable, Equatable {
    public struct Comparison: Codable, Sendable, Equatable {
        public var previousRunAt: Date
        public var newCount: Int
        /// Errors of the previous analysis that are gone.
        public var fixed: [StaticIssue]
    }

    public var issues: [StaticIssue]
    /// Errors not tied to a file (internal errors, bad configuration).
    public var generalErrors: [String]
    public var config: PHPStanConfig?
    public var comparison: Comparison?

    public init(issues: [StaticIssue], generalErrors: [String] = [], config: PHPStanConfig? = nil, comparison: Comparison? = nil) {
        self.issues = issues
        self.generalErrors = generalErrors
        self.config = config
        self.comparison = comparison
    }

    public var isClean: Bool { issues.isEmpty && generalErrors.isEmpty }
    /// Files with at least one error, in path order.
    public var files: [String] { Array(Set(issues.map(\.path))).sorted() }

    /// Marks what is new compared with `previous` and lists what was fixed. Matching ignores
    /// lines and counts duplicates (the same message twice in a file is two errors).
    public func compared(with previous: PHPStanReport, at date: Date) -> PHPStanReport {
        var remaining: [String: Int] = [:]
        for issue in previous.issues { remaining[issue.matchKey, default: 0] += 1 }
        var result = self
        var newCount = 0
        for i in result.issues.indices {
            let key = result.issues[i].matchKey
            if let n = remaining[key], n > 0 {
                remaining[key] = n - 1
                result.issues[i].isNew = false
            } else {
                result.issues[i].isNew = true
                newCount += 1
            }
        }
        var fixed: [StaticIssue] = []
        for issue in previous.issues {
            if let n = remaining[issue.matchKey], n > 0 {
                remaining[issue.matchKey] = n - 1
                var f = issue
                f.isNew = nil
                fixed.append(f)
            }
        }
        result.comparison = Comparison(previousRunAt: date, newCount: newCount, fixed: fixed)
        return result
    }
}

/// What phpstan.neon declares: read from the file, PHPStan itself is not run.
public struct PHPStanConfig: Codable, Sendable, Equatable {
    public var file: String
    /// "0"…"10" or "max"; nil when the file does not set it (PHPStan then asks for --level).
    public var level: String?
    public var paths: [String]
    /// Included baseline files, relative to the project root.
    public var baselines: [String]
    /// Errors the baselines hide (sum of their `count:` entries).
    public var baselineErrors: Int?

    public static let fileNames = ["phpstan.neon", "phpstan.neon.dist", "phpstan.dist.neon"]

    public static func read(root: URL) -> PHPStanConfig? {
        guard let name = fileNames.first(where: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }),
              let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) else { return nil }
        var config = parse(text, file: name)
        // The .dist file is often included by the local one: take what the local one lacks.
        if name == "phpstan.neon", let dist = fileNames.dropFirst().first(where: { config.includes(of: text).contains($0) }),
           let distText = try? String(contentsOf: root.appendingPathComponent(dist), encoding: .utf8) {
            let other = parse(distText, file: dist)
            if config.level == nil { config.level = other.level }
            if config.paths.isEmpty { config.paths = other.paths }
            config.baselines += other.baselines.filter { !config.baselines.contains($0) }
        }
        var total = 0, found = false
        for baseline in config.baselines {
            guard let text = try? String(contentsOf: root.appendingPathComponent(baseline), encoding: .utf8) else { continue }
            found = true
            total += baselineCount(text)
        }
        config.baselineErrors = found ? total : nil
        return config
    }

    /// Line-based: enough for `level:`, `paths:` and `includes:` as PHPStan's docs write them.
    static func parse(_ text: String, file: String) -> PHPStanConfig {
        var config = PHPStanConfig(file: file, level: nil, paths: [], baselines: [], baselineErrors: nil)
        var list: String?
        var listIndent = 0
        for raw in text.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " }.count
            if let current = list {
                if trimmed.hasPrefix("- "), indent >= listIndent {
                    let value = unquote(String(trimmed.dropFirst(2)))
                    if current == "paths" { config.paths.append(value) }
                    if current == "includes", value.lowercased().contains("baseline") { config.baselines.append(normalize(value)) }
                    continue
                }
                list = nil
            }
            if trimmed.hasPrefix("level:") {
                let value = unquote(String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces))
                if !value.isEmpty { config.level = value }
            } else if trimmed == "paths:" || trimmed == "includes:" {
                list = String(trimmed.dropLast())
                listIndent = indent
            }
        }
        return config
    }

    func includes(of text: String) -> [String] {
        var result: [String] = []
        var inIncludes = false
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == "includes:" { inIncludes = true; continue }
            if inIncludes {
                if trimmed.hasPrefix("- ") { result.append(Self.normalize(Self.unquote(String(trimmed.dropFirst(2))))) }
                else if !trimmed.isEmpty { inIncludes = false }
            }
        }
        return result
    }

    /// Sum of `count: N` (PHPStan writes one per pattern), or the patterns when there is none.
    static func baselineCount(_ text: String) -> Int {
        var counts = 0, patterns = 0
        for raw in text.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("count:"), let n = Int(t.dropFirst(6).trimmingCharacters(in: .whitespaces)) { counts += n }
            if t.hasPrefix("message:") || t.hasPrefix("rawMessage:") || t.hasPrefix("'message' =>") || t.hasPrefix("'rawMessage' =>") { patterns += 1 }
            if t.hasPrefix("'count' =>"), let n = Int(t.dropFirst(10).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))) { counts += n }
        }
        return counts > 0 ? counts : patterns
    }

    static func unquote(_ s: String) -> String {
        var v = s.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, let f = v.first, f == "'" || f == "\"", v.last == f { v = String(v.dropFirst().dropLast()) }
        return v
    }

    static func normalize(_ path: String) -> String {
        var p = path
        while p.hasPrefix("./") { p.removeFirst(2) }
        return p
    }
}

public enum PHPStanError: Error, Equatable, LocalizedError {
    /// No JSON in the output: bad configuration, missing path, crash (message = last lines).
    case noReport(String)

    public var errorDescription: String? {
        switch self {
        case .noReport(let detail): detail.isEmpty ? "PHPStan produced no report." : detail
        }
    }
}

/// Command line and output of `phpstan analyse --error-format=json` (also Larastan, which is
/// a PHPStan extension). The JSON goes to stdout, notes and progress to stderr; nothing is
/// written in the project. Exit code: 0 no errors, 1 errors (or a configuration error, with no
/// JSON). Verified with PHPStan 2.3.
public enum PHPStanCommand {
    public static let binary = "vendor/bin/phpstan"
    /// `QualityRun.tool`.
    public static let tool = "phpstan"

    /// `files` limits the analysis (relative paths); otherwise the config's paths.
    public static func arguments(files: [String] = []) -> [String] {
        ["analyse", "--error-format=json", "--no-progress", "--no-interaction", "--memory-limit=2G"] + files
    }

    public static func parse(stdout: String, stderr: String, paths: PathMapper? = nil) throws -> PHPStanReport {
        guard let json = PintCommand.jsonObject(in: stdout, startingWith: "{\"totals\"") else {
            let lines = (stdout + "\n" + stderr).split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("Note: Using configuration file") }
            throw PHPStanError.noReport(lines.prefix(6).joined(separator: "\n"))
        }
        func relative(_ path: String) -> String {
            // PHPStan appends " (in context of class X)" to trait files.
            let clean = path.range(of: " (in context of").map { String(path[..<$0.lowerBound]) } ?? path
            guard clean.hasPrefix("/") else { return clean }
            return paths?.relative(clean) ?? clean
        }
        var issues: [StaticIssue] = []
        let files = json["files"] as? [String: Any] ?? [:]
        for name in files.keys.sorted() {
            guard let file = files[name] as? [String: Any], let messages = file["messages"] as? [[String: Any]] else { continue }
            let path = relative(name)
            for m in messages {
                issues.append(StaticIssue(path: path, line: m["line"] as? Int, message: m["message"] as? String ?? "",
                                          identifier: m["identifier"] as? String, tip: m["tip"] as? String,
                                          ignorable: m["ignorable"] as? Bool ?? true))
            }
        }
        issues.sort { ($0.path, $0.line ?? 0) < ($1.path, $1.line ?? 0) }
        let general = (json["errors"] as? [Any] ?? []).map { "\($0)" }
        return PHPStanReport(issues: issues, generalErrors: general)
    }
}
