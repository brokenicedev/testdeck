import Foundation

/// Checks a version against a Composer constraint ("^8.2", "~8.1.0", ">=8.1 <8.4", "^8.1|^8.2",
/// "8.3.*"). Used to compare the PHP of an environment with `require.php`.
public enum ComposerConstraint {
    /// nil when the constraint cannot be understood (the caller reports "unknown", not "ok").
    public static func isSatisfied(_ version: SemanticVersion, by constraint: String) -> Bool? {
        let alternatives = constraint.replacingOccurrences(of: "||", with: "|").split(separator: "|")
        var understood = false
        for alternative in alternatives {
            let parts = alternative.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
            guard !parts.isEmpty else { continue }
            var all = true
            for part in parts {
                guard let ok = check(version, part) else { return nil }
                understood = true
                if !ok { all = false; break }
            }
            if all { return true }
        }
        return understood ? false : nil
    }

    private static func check(_ v: SemanticVersion, _ raw: String) -> Bool? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s == "*" { return true }
        let ops = [">=", "<=", "!=", ">", "<", "=", "^", "~"]
        let op = ops.first { s.hasPrefix($0) } ?? ""
        s.removeFirst(op.count)
        s = s.trimmingCharacters(in: .whitespaces)

        // Wildcards: 8.3.* / 8.*
        if s.hasSuffix(".*") || s.hasSuffix(".x") {
            let base = s.dropLast(2).split(separator: ".").compactMap { Int($0) }
            guard !base.isEmpty else { return nil }
            let have = [v.major, v.minor, v.patch]
            return zip(base, have).allSatisfy { $0 == $1 }
        }
        guard let target = SemanticVersion(s) else { return nil }
        let given = s.split(separator: ".").count
        switch op {
        case ">=": return v >= target
        case "<=": return v <= target
        case ">": return v > target
        case "<": return v < target
        case "!=": return v != target
        case "^":
            // ^8.2 → >=8.2 <9 ; ^0.3 → >=0.3 <0.4
            let upper = target.major > 0 ? SemanticVersion("\(target.major + 1)")! : SemanticVersion("0.\(target.minor + 1)")!
            return v >= target && v < upper
        case "~":
            // ~8.1 → >=8.1 <9 ; ~8.1.2 → >=8.1.2 <8.2
            let upper = given >= 3 ? SemanticVersion("\(target.major).\(target.minor + 1)")! : SemanticVersion("\(target.major + 1)")!
            return v >= target && v < upper
        default:
            // Exact: "8.3" matches 8.3.x
            if given == 1 { return v.major == target.major }
            if given == 2 { return v.major == target.major && v.minor == target.minor }
            return v == target
        }
    }
}
