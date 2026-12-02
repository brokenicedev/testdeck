import Foundation

/// A file Pint would change (check) or changed (fix).
public struct StyleIssue: Codable, Sendable, Equatable, Identifiable, Hashable {
    /// Relative to the project root.
    public var path: String
    /// PHP CS Fixer rules that apply ("single_quote", "no_unused_imports"…).
    public var fixers: [String]
    /// Unified diff of the change, without the ---/+++ header.
    public var diff: String?
    public var id: String { path }

    public init(path: String, fixers: [String], diff: String? = nil) {
        self.path = path
        self.fixers = fixers
        self.diff = diff
    }
}

/// A file Pint could not process (usually a syntax error).
public struct StyleError: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var path: String
    public var message: String
    public var id: String { path }

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// Result of one Pint execution.
public struct PintReport: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        /// `--test`: nothing is written.
        case check
        /// Files are rewritten.
        case fix
    }

    public var mode: Mode
    public var files: [StyleIssue]
    public var errors: [StyleError]

    public init(mode: Mode, files: [StyleIssue], errors: [StyleError]) {
        self.mode = mode
        self.files = files
        self.errors = errors
    }

    public var isClean: Bool { files.isEmpty && errors.isEmpty }
}

public enum PintError: Error, Equatable, LocalizedError {
    /// No report in the output: Pint did not start or crashed (message = last output lines).
    case noReport(String)

    public var errorDescription: String? {
        switch self {
        case .noReport(let detail): detail.isEmpty ? "Pint produced no report." : detail
        }
    }
}

/// Command-line arguments and output parsing for Laravel Pint.
///
/// Pint prints its own JSON summary on stdout (`--format=json`: files, rules, syntax errors) and,
/// with `--output-to-file=php://stderr --output-format=json -v`, the PHP CS Fixer report with the
/// diff of every file on stderr: nothing is written in the project, same in Docker.
/// Verified with Pint 1.32 (PHP CS Fixer 3.95). Exit code: 0 clean / fixed, 1 issues or errors.
public enum PintCommand {
    public static let binary = "vendor/bin/pint"

    static let reporting = ["-v", "--format=json", "--output-to-file=php://stderr", "--output-format=json"]

    /// `files` limits the run (relative paths); `dirty` = only files with uncommitted changes (Git only).
    public static func arguments(mode: PintReport.Mode, files: [String] = [], dirty: Bool = false) -> [String] {
        (mode == .check ? ["--test"] : []) + (dirty ? ["--dirty"] : []) + reporting + files
    }

    /// Parses a run. `paths` maps absolute paths (container or local) back to relative ones.
    public static func parse(stdout: String, stderr: String, mode: PintReport.Mode, paths: PathMapper? = nil) throws -> PintReport {
        let summary = jsonObject(in: stdout, startingWith: "{\"tool\"")
        let fixer = jsonObject(in: stderr, startingWith: "{\"about\"")
        guard summary != nil || fixer != nil else {
            let tail = (stderr + "\n" + stdout).split(separator: "\n").suffix(6).joined(separator: "\n")
            throw PintError.noReport(tail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        func relative(_ path: String) -> String {
            guard path.hasPrefix("/") else { return path }
            return paths?.relative(path) ?? path
        }

        var issues: [String: StyleIssue] = [:]
        var order: [String] = []
        for file in (summary?["files"] as? [[String: Any]]) ?? [] {
            guard let path = file["path"] as? String else { continue }
            let p = relative(path)
            if issues[p] == nil { order.append(p) }
            issues[p] = StyleIssue(path: p, fixers: file["fixers"] as? [String] ?? [])
        }
        for file in (fixer?["files"] as? [[String: Any]]) ?? [] {
            guard let name = file["name"] as? String else { continue }
            let p = relative(name)
            var issue = issues[p] ?? StyleIssue(path: p, fixers: [])
            if issue.fixers.isEmpty { issue.fixers = file["appliedFixers"] as? [String] ?? [] }
            if let diff = file["diff"] as? String { issue.diff = stripHeader(diff) }
            if issues[p] == nil { order.append(p) }
            issues[p] = issue
        }
        let errors = ((summary?["errors"] as? [[String: Any]]) ?? []).compactMap { e -> StyleError? in
            guard let path = e["path"] as? String else { return nil }
            return StyleError(path: relative(path), message: e["message"] as? String ?? "")
        }
        return PintReport(mode: mode, files: order.compactMap { issues[$0] }, errors: errors)
    }

    /// Drops the "--- /abs/path" / "+++ /abs/path" lines (absolute, container paths).
    static func stripHeader(_ diff: String) -> String {
        var lines = diff.components(separatedBy: "\n")
        while let first = lines.first, first.hasPrefix("--- ") || first.hasPrefix("+++ ") { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    /// The JSON object that starts with `prefix` (other output may surround it, e.g. PHP warnings).
    static func jsonObject(in text: String, startingWith prefix: String) -> [String: Any]? {
        var search = text.startIndex..<text.endIndex
        while let start = text.range(of: prefix, range: search) {
            // The object ends at the matching brace: try each closing brace from the end.
            let candidate = text[start.lowerBound...]
            var end = candidate.endIndex
            while let close = candidate[..<end].lastIndex(of: "}") {
                if let data = String(candidate[...close]).data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return object
                }
                end = close
            }
            search = start.upperBound..<text.endIndex
        }
        return nil
    }
}
