import Foundation

/// One line of a unified diff, with its line numbers in the old and new file.
public struct DiffLine: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case hunk, context, added, removed }

    public var id: Int
    public var kind: Kind
    public var text: String
    public var oldLine: Int?
    public var newLine: Int?
}

public enum UnifiedDiff {
    /// Lines of a unified diff (headers already removed or skipped).
    public static func lines(_ diff: String) -> [DiffLine] {
        var result: [DiffLine] = []
        var old = 0, new = 0
        for raw in diff.components(separatedBy: "\n") {
            if raw.hasPrefix("--- ") || raw.hasPrefix("+++ ") || raw.hasPrefix("\\ ") { continue }
            if raw.hasPrefix("@@") {
                (old, new) = hunkStart(raw)
                result.append(DiffLine(id: result.count, kind: .hunk, text: raw))
                continue
            }
            guard !result.isEmpty else { continue }
            switch raw.first {
            case "+":
                result.append(DiffLine(id: result.count, kind: .added, text: String(raw.dropFirst()), newLine: new))
                new += 1
            case "-":
                result.append(DiffLine(id: result.count, kind: .removed, text: String(raw.dropFirst()), oldLine: old))
                old += 1
            case " ":
                result.append(DiffLine(id: result.count, kind: .context, text: String(raw.dropFirst()), oldLine: old, newLine: new))
                old += 1
                new += 1
            default:
                continue  // trailing empty line
            }
        }
        return result
    }

    /// First line of the current file that would change (to open the editor there).
    public static func firstChangedLine(_ diff: String) -> Int? {
        let all = lines(diff)
        if let removed = all.first(where: { $0.kind == .removed }) { return removed.oldLine }
        // Only additions: the line before which they are inserted.
        guard let index = all.firstIndex(where: { $0.kind == .added }) else { return nil }
        return all[..<index].last(where: { $0.oldLine != nil })?.oldLine.map { $0 + 1 } ?? 1
    }

    /// Counts of added and removed lines.
    public static func stats(_ diff: String) -> (added: Int, removed: Int) {
        let all = lines(diff)
        return (all.filter { $0.kind == .added }.count, all.filter { $0.kind == .removed }.count)
    }

    /// "@@ -1,10 +1,15 @@" → (1, 1)
    static func hunkStart(_ header: String) -> (Int, Int) {
        let parts = header.split(separator: " ")
        func start(_ prefix: Character) -> Int {
            guard let part = parts.first(where: { $0.first == prefix }) else { return 1 }
            return Int(part.dropFirst().split(separator: ",").first ?? "1") ?? 1
        }
        return (start("-"), start("+"))
    }
}
