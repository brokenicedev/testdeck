import Foundation

/// Line diff between expected and actual values (LCS), for the Inspector.
public enum TextDiff {
    public struct Line: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable { case same, removed, added }
        public var id: Int
        public var kind: Kind
        public var text: String
    }

    /// Expected lines appear as `.removed`, actual lines as `.added` (as in a unified diff).
    public static func lines(expected: String, actual: String) -> [Line] {
        let a = expected.components(separatedBy: "\n")
        let b = actual.components(separatedBy: "\n")
        // Keep it bounded: very large values fall back to "all removed / all added".
        guard a.count * b.count <= 4_000_000 else {
            return (a.map { (Line.Kind.removed, $0) } + b.map { (Line.Kind.added, $0) })
                .enumerated().map { Line(id: $0.offset, kind: $0.element.0, text: $0.element.1) }
        }
        var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var result: [(Line.Kind, String)] = []
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { result.append((.same, a[i])); i += 1; j += 1 }
            else if lcs[i + 1][j] >= lcs[i][j + 1] { result.append((.removed, a[i])); i += 1 }
            else { result.append((.added, b[j])); j += 1 }
        }
        result += a[i...].map { (.removed, $0) }
        result += b[j...].map { (.added, $0) }
        return result.enumerated().map { Line(id: $0.offset, kind: $0.element.0, text: $0.element.1) }
    }

    /// When both values are JSON (possibly quoted as PHP strings), pretty-printed with sorted
    /// keys so the diff shows real differences, not formatting.
    public static func normalizedJSON(expected: String, actual: String) -> (String, String)? {
        guard let e = prettyJSON(expected), let a = prettyJSON(actual) else { return nil }
        return (e, a)
    }

    static func prettyJSON(_ value: String) -> String? {
        var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") { s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\'", with: "'") }
        guard let first = s.first, first == "{" || first == "[",
              let object = try? JSONSerialization.jsonObject(with: Data(s.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A "path:line" frame of a failure's stack, with the file it maps to on this Mac.
public struct StackFrame: Sendable, Equatable, Identifiable {
    public var id: Int
    /// As reported (may be a container path).
    public var reportedPath: String
    public var line: Int
    /// Relative to the project root when the frame is inside it.
    public var relativePath: String?
    /// Local file to open, when it exists on this Mac.
    public var localFile: URL?

    /// Frames in the project's own code (not vendor/) are the interesting ones.
    public var isProjectCode: Bool {
        guard let relativePath else { return false }
        return !relativePath.hasPrefix("vendor/")
    }

    public var displayPath: String { relativePath ?? reportedPath }
}

public enum StackTrace {
    /// Parses "path:line" lines (PHPUnit / Pest `details`, JUnit text).
    /// `processRoot` is the root as the process saw it (container path for Docker profiles);
    /// paths under it are mapped to `localRoot`.
    public static func frames(in text: String, processRoot: String, localRoot: URL) -> [StackFrame] {
        frames(in: text, paths: PathMapper(processRoot: processRoot, localRoot: localRoot.path), localRoot: localRoot)
    }

    /// Frames mapped with `paths` (symlinked vendor packages included).
    public static func frames(in text: String, paths: PathMapper, localRoot: URL) -> [StackFrame] {
        var frames: [StackFrame] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("at ") { line.removeFirst(3) }
            guard let colon = line.lastIndex(of: ":"), let number = Int(line[line.index(after: colon)...]) else { continue }
            let path = String(line[..<colon])
            guard path.hasSuffix(".php") || path.hasSuffix(".js") || path.hasSuffix(".ts") else { continue }
            var relative = paths.relative(path)
            var local: URL? = relative.map { localRoot.appendingPathComponent($0) }
            if relative == nil, path.hasPrefix("/") { local = URL(fileURLWithPath: path) }
            if relative == nil, !path.hasPrefix("/") { relative = path }
            if let file = local, !FileManager.default.fileExists(atPath: file.path) { local = nil }
            frames.append(StackFrame(id: frames.count, reportedPath: path, line: number, relativePath: relative, localFile: local))
        }
        return frames
    }
}

extension TestOutcome {
    /// Markdown summary, for "Copy as Markdown" / issue trackers / reports.
    public func markdown(projectName: String? = nil) -> String {
        var s = "### \(status.rawValue.capitalized): \(name)\n\n"
        if let file { s += "- File: `\(file)\(line.map { ":\($0)" } ?? "")`\n" }
        if let className { s += "- Class: `\(className)`\n" }
        if let durationMs { s += String(format: "- Duration: %.0f ms\n", durationMs) }
        if let projectName { s += "- Project: \(projectName)\n" }
        if let message, !message.isEmpty { s += "\n```\n\(message)\n```\n" }
        if let expected, let actual {
            s += "\n**Expected**\n```\n\(expected)\n```\n**Actual**\n```\n\(actual)\n```\n"
        }
        if let details, !details.isEmpty { s += "\n**Stack**\n```\n\(details)\n```\n" }
        return s
    }
}
