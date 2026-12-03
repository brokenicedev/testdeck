import Foundation

/// Export formats. PDF is drawn by the app from the HTML (it needs a web view).
public enum ReportFormat: String, CaseIterable, Sendable, Identifiable {
    case markdown, html, json, csv, junit, pdf

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .markdown: "Markdown"
        case .html: "HTML"
        case .json: "JSON"
        case .csv: "CSV"
        case .junit: "JUnit XML"
        case .pdf: "PDF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .html: "html"
        case .json: "json"
        case .csv: "csv"
        case .junit: "xml"
        case .pdf: "pdf"
        }
    }

    /// JUnit describes one run: a comparison has no JUnit form.
    public static let comparisonFormats: [ReportFormat] = [.markdown, .html, .json, .csv, .pdf]
}

public enum ReportRenderer {
    // MARK: Single run

    public static func render(_ report: RunReport, as format: ReportFormat) -> String {
        switch format {
        case .markdown: markdown(report)
        case .html, .pdf: html(report)
        case .json: json(report)
        case .csv: csv(report)
        case .junit: junit(report)
        }
    }

    public static func render(_ comparison: RunComparison, as format: ReportFormat) -> String {
        switch format {
        case .markdown: markdown(comparison)
        case .html, .pdf, .junit: html(comparison)
        case .json: json(comparison)
        case .csv: csv(comparison)
        }
    }

    /// "Pulse-2026-12-03-1004-failed" (no characters that need escaping in a file name).
    public static func fileName(_ report: RunReport) -> String {
        fileName(project: report.project, startedAt: report.startedAt, status: report.status)
    }

    public static func fileName(project: String, startedAt: Date, status: String) -> String {
        sanitize("\(project)-\(stamp(startedAt))-\(status)")
    }

    public static func fileName(_ comparison: RunComparison) -> String {
        sanitize("\(comparison.head.project)-compare-\(stamp(comparison.base.startedAt))-vs-\(stamp(comparison.head.startedAt))")
    }

    static func sanitize(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return f.string(from: date)
    }

    static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    static func seconds(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        return ms < 1000 ? String(format: "%.0f ms", ms) : String(format: "%.2f s", ms / 1000)
    }

    static func percent(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: "%.1f%%", v * 100)
    }

    static func statusWord(_ s: TestStatus?) -> String {
        guard let s else { return "—" }
        return switch s {
        case .error: "error"
        case .notRun: "not run"
        default: s.rawValue
        }
    }

    static func runStatusWord(_ s: String) -> String {
        switch s {
        case "passed": "Passed"
        case "failed": "Failed"
        case "cancelled": "Stopped"
        case "timedOut": "Timed out"
        case "runnerError": "Runner error"
        case "couldNotRun": "Could not run"
        default: s
        }
    }

    // MARK: Markdown

    static func mdEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func markdown(_ r: RunReport) -> String {
        var out = "# \(r.project) — \(r.framework) run: \(runStatusWord(r.status))\n\n"
        out += "| | |\n|---|---|\n"
        out += "| Scope | \(mdEscape(r.title)) |\n"
        out += "| Started | \(dateText(r.startedAt)) |\n"
        out += "| Duration | \(seconds(r.durationMs)) |\n"
        out += "| Tests | \(r.total): \(r.passed) passed, \(r.failed) failed, \(r.skipped) skipped\(r.risky > 0 ? ", \(r.risky) risky" : "") |\n"
        if let c = r.lineCoverage { out += "| Line coverage | \(percent(c)) |\n" }
        if let e = r.environment { out += "| Environment | \(mdEscape(e)) |\n" }
        if let b = r.gitBranch { out += "| Branch | `\(b)` |\n" }
        if let sha = r.gitSha { out += "| Commit | `\(sha.prefix(12))`\(r.gitDirty == true ? " (uncommitted changes)" : "") |\n" }
        if let d = r.statusDetail { out += "| Note | \(mdEscape(d)) |\n" }
        if let gate = r.gate {
            out += "\n## Quality Gate: \(gate.status.rawValue)\n\n"
            for c in gate.checks { out += "- \(c.status == .passed ? "✅" : c.status == .failed ? "❌" : "⚪️") **\(c.title)** — \(c.detail)\n" }
        }
        let failures = r.failures
        if !failures.isEmpty {
            out += "\n## Failures (\(failures.count))\n"
            for f in failures {
                out += "\n### ❌ \(f.group.isEmpty ? "" : f.group + " › ")\(f.name)\n\n"
                if let file = f.file { out += "`\(file)\(f.line.map { ":\($0)" } ?? "")`\n\n" }
                if let m = f.message { out += "```\n\(m)\n```\n" }
            }
        }
        out += "\n## All tests\n\n| Status | Test | File | Duration |\n|---|---|---|---|\n"
        for e in r.entries {
            out += "| \(statusWord(e.status)) | \(mdEscape(e.group.isEmpty ? e.name : e.group + " › " + e.name)) | \(e.file.map { "`\($0)`" } ?? "") | \(seconds(e.durationMs)) |\n"
        }
        out += "\n<sub>Command: `\(r.command.replacingOccurrences(of: "`", with: "'"))` · Generated by TestDeck on \(dateText(r.generatedAt))</sub>\n"
        return out
    }

    static func markdown(_ c: RunComparison) -> String {
        var out = "# \(c.head.project) — comparison\n\n"
        out += "| | Before | After |\n|---|---|---|\n"
        out += "| Run | \(dateText(c.base.startedAt)) | \(dateText(c.head.startedAt)) |\n"
        out += "| Scope | \(mdEscape(c.base.title)) | \(mdEscape(c.head.title)) |\n"
        out += "| Result | \(runStatusWord(c.base.status)) | \(runStatusWord(c.head.status)) |\n"
        out += "| Tests | \(c.base.total) | \(c.head.total) |\n"
        out += "| Failed | \(c.base.failed) | \(c.head.failed) |\n"
        out += "| Duration | \(seconds(c.base.durationMs)) | \(seconds(c.head.durationMs)) |\n"
        if c.base.lineCoverage != nil || c.head.lineCoverage != nil {
            out += "| Line coverage | \(percent(c.base.lineCoverage)) | \(percent(c.head.lineCoverage)) |\n"
        }
        if let b = c.base.gitBranch, let h = c.head.gitBranch { out += "| Branch | `\(b)` | `\(h)` |\n" }
        if let b = c.base.gitSha, let h = c.head.gitSha { out += "| Commit | `\(b.prefix(12))` | `\(h.prefix(12))` |\n" }
        func section(_ title: String, _ list: [RunComparison.Change], durations: Bool = false) {
            guard !list.isEmpty else { return }
            out += "\n## \(title) (\(list.count))\n\n"
            for ch in list {
                out += "- \(mdEscape(ch.group.isEmpty ? ch.name : ch.group + " › " + ch.name))"
                if durations { out += " — \(seconds(ch.beforeMs)) → \(seconds(ch.afterMs))" }
                else if ch.before != nil, ch.after != nil { out += " — \(statusWord(ch.before)) → \(statusWord(ch.after))" }
                if let m = ch.message, ch.after?.isFailure == true { out += "  \n  `\(mdEscape(String(m.prefix(200))))`" }
                out += "\n"
            }
        }
        section("New failures", c.newFailures)
        section("Fixed", c.fixed)
        section("Still failing", c.stillFailing)
        section("Added tests", c.added)
        section("Removed tests", c.removed)
        section("Slower", c.slower, durations: true)
        section("Faster", c.faster, durations: true)
        if c.newFailures.isEmpty && c.fixed.isEmpty && c.stillFailing.isEmpty && c.added.isEmpty && c.removed.isEmpty {
            out += "\nNo test changed result.\n"
        }
        out += "\n<sub>Generated by TestDeck on \(dateText(c.head.generatedAt))</sub>\n"
        return out
    }

    // MARK: JSON

    static func jsonEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func json(_ r: RunReport) -> String {
        String(decoding: (try? jsonEncoder().encode(r)) ?? Data(), as: UTF8.self)
    }

    static func json(_ c: RunComparison) -> String {
        String(decoding: (try? jsonEncoder().encode(c)) ?? Data(), as: UTF8.self)
    }

    // MARK: CSV

    static func csvField(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        var v = s
        // A leading = + - @ would be a formula in spreadsheets.
        if let first = v.first, "=+-@".contains(first) { v = "'" + v }
        return v.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
            ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }

    static func csv(_ r: RunReport) -> String {
        var rows = ["status,group,test,file,line,duration_ms,message"]
        for e in r.entries {
            rows.append([statusWord(e.status), e.group, e.name, e.file ?? "", e.line.map(String.init) ?? "",
                         e.durationMs.map { String(format: "%.1f", $0) } ?? "", e.message ?? ""].map(csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    static func csv(_ c: RunComparison) -> String {
        var rows = ["change,group,test,file,before,after,before_ms,after_ms,message"]
        func add(_ kind: String, _ list: [RunComparison.Change]) {
            for ch in list {
                rows.append([kind, ch.group, ch.name, ch.file ?? "", ch.before.map(statusWord) ?? "", ch.after.map(statusWord) ?? "",
                             ch.beforeMs.map { String(format: "%.1f", $0) } ?? "", ch.afterMs.map { String(format: "%.1f", $0) } ?? "",
                             ch.message ?? ""].map(csvField).joined(separator: ","))
            }
        }
        add("new failure", c.newFailures)
        add("fixed", c.fixed)
        add("still failing", c.stillFailing)
        add("added", c.added)
        add("removed", c.removed)
        add("slower", c.slower)
        add("faster", c.faster)
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: JUnit

    static func xml(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                // XML 1.0 forbids other control characters.
                if scalar.value >= 0x20 { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    static func junit(_ r: RunReport) -> String {
        let groups = Dictionary(grouping: r.entries, by: \.group)
        let order = r.entries.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        func time(_ ms: Double?) -> String { String(format: "%.3f", (ms ?? 0) / 1000) }
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<testsuites name=\"\(xml(r.project + " — " + r.title))\" tests=\"\(r.total)\" failures=\"\(r.count([.failed]))\" errors=\"\(r.count([.error]))\" skipped=\"\(r.skipped)\" time=\"\(time(r.durationMs))\" timestamp=\"\(ISO8601DateFormatter().string(from: r.startedAt))\">\n"
        for name in order {
            let entries = groups[name] ?? []
            let ms = entries.compactMap(\.durationMs).reduce(0, +)
            out += "  <testsuite name=\"\(xml(name.isEmpty ? r.framework : name))\" tests=\"\(entries.count)\" failures=\"\(entries.filter { $0.status == .failed }.count)\" errors=\"\(entries.filter { $0.status == .error }.count)\" skipped=\"\(entries.filter { $0.status == .skipped || $0.status == .incomplete }.count)\" time=\"\(time(ms))\">\n"
            for e in entries {
                var attrs = "name=\"\(xml(e.name))\" classname=\"\(xml(e.group))\" time=\"\(time(e.durationMs))\""
                if let f = e.file { attrs += " file=\"\(xml(f))\"" }
                if let l = e.line { attrs += " line=\"\(l)\"" }
                switch e.status {
                case .failed, .error:
                    let tag = e.status == .error ? "error" : "failure"
                    out += "    <testcase \(attrs)>\n      <\(tag) message=\"\(xml(e.message ?? ""))\">\(xml(e.failureText ?? ""))</\(tag)>\n    </testcase>\n"
                case .skipped, .incomplete:
                    out += "    <testcase \(attrs)>\n      <skipped\(e.message.map { " message=\"\(xml($0))\"" } ?? "")/>\n    </testcase>\n"
                default:
                    out += "    <testcase \(attrs)/>\n"
                }
            }
            out += "  </testsuite>\n"
        }
        out += "</testsuites>\n"
        return out
    }

    // MARK: HTML

    static func h(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static let style = """
    :root { color-scheme: light dark; --fg:#1d1d1f; --muted:#6e6e73; --bg:#ffffff; --card:#f5f5f7; --line:#e5e5ea;
            --green:#1f9d55; --red:#d63a3a; --orange:#d97706; --gray:#8e8e93; }
    @media (prefers-color-scheme: dark) { :root { --fg:#f5f5f7; --muted:#a1a1a6; --bg:#1c1c1e; --card:#2c2c2e; --line:#3a3a3c; } }
    * { box-sizing: border-box; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
    body { font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: var(--fg); background: var(--bg);
           margin: 0 auto; max-width: 1100px; padding: 32px; }
    h1 { font-size: 24px; margin: 0 0 4px; } h2 { font-size: 17px; margin: 28px 0 10px; }
    .sub { color: var(--muted); margin-bottom: 20px; }
    .badge { display:inline-block; padding: 2px 10px; border-radius: 999px; font-weight: 600; font-size: 13px; color: #fff; }
    .passed { background: var(--green); } .failed, .error, .runnerError, .timedOut { background: var(--red); }
    .cancelled, .couldNotRun, .skipped, .incomplete, .risky { background: var(--gray); }
    .tiles { display: grid; grid-template-columns: repeat(auto-fit, minmax(140px, 1fr)); gap: 10px; }
    .tile { background: var(--card); border-radius: 12px; padding: 12px 14px; }
    .tile b { display: block; font-size: 22px; } .tile span { color: var(--muted); font-size: 12px; }
    table { width: 100%; border-collapse: collapse; } th, td { text-align: left; padding: 6px 8px; border-bottom: 1px solid var(--line); vertical-align: top; }
    th { color: var(--muted); font-weight: 600; font-size: 12px; text-transform: uppercase; letter-spacing: .03em; }
    td.num { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
    code, pre { font: 12px/1.4 ui-monospace, Menlo, monospace; } pre { background: var(--card); border-radius: 8px; padding: 10px; white-space: pre-wrap; word-break: break-word; margin: 6px 0 0; }
    .failure { border: 1px solid var(--line); border-left: 4px solid var(--red); border-radius: 10px; padding: 10px 12px; margin-bottom: 10px; break-inside: avoid; }
    .dot { display:inline-block; width: 9px; height: 9px; border-radius: 50%; margin-right: 6px; }
    .muted { color: var(--muted); } .up { color: var(--red); } .down { color: var(--green); }
    footer { margin-top: 32px; color: var(--muted); font-size: 12px; }
    @media print { body { padding: 0; max-width: none; } h2 { break-after: avoid; } tr { break-inside: avoid; } }
    """

    static func page(_ title: String, _ body: String) -> String {
        "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            + "<title>\(h(title))</title><style>\(style)</style></head><body>\n\(body)\n</body></html>\n"
    }

    static func tile(_ value: String, _ label: String) -> String {
        "<div class=\"tile\"><b>\(h(value))</b><span>\(h(label))</span></div>"
    }

    static func dot(_ s: TestStatus?) -> String {
        "<span class=\"dot \(s.map { $0.rawValue } ?? "skipped")\"></span>"
    }

    static func html(_ r: RunReport) -> String {
        var b = "<h1>\(h(r.project)) <span class=\"badge \(h(r.status))\">\(h(runStatusWord(r.status)))</span></h1>\n"
        var sub = [r.framework, r.title, dateText(r.startedAt)]
        if let e = r.environment { sub.append(e) }
        if let br = r.gitBranch { sub.append(br + (r.gitSha.map { " @ " + String($0.prefix(8)) } ?? "") + (r.gitDirty == true ? " (dirty)" : "")) }
        b += "<div class=\"sub\">\(h(sub.joined(separator: " · ")))</div>\n<div class=\"tiles\">"
        b += tile("\(r.total)", "Tests") + tile("\(r.passed)", "Passed") + tile("\(r.failed)", "Failed") + tile("\(r.skipped)", "Skipped")
        if r.risky > 0 { b += tile("\(r.risky)", "Risky") }
        b += tile(seconds(r.durationMs), "Duration")
        if let c = r.lineCoverage { b += tile(percent(c), "Line coverage") }
        b += "</div>\n"
        if let d = r.statusDetail { b += "<p class=\"failure\">\(h(d))</p>\n" }
        if let gate = r.gate {
            b += "<h2>Quality Gate: \(h(gate.status.rawValue))</h2><table>"
            for c in gate.checks {
                let s: TestStatus = c.status == .passed ? .passed : c.status == .failed ? .failed : .skipped
                b += "<tr><td>\(dot(s))\(h(c.title))</td><td class=\"muted\">\(h(c.detail))</td></tr>"
            }
            b += "</table>\n"
        }
        let failures = r.failures
        if !failures.isEmpty {
            b += "<h2>Failures (\(failures.count))</h2>\n"
            for f in failures {
                b += "<div class=\"failure\"><b>\(h(f.group.isEmpty ? f.name : f.group + " › " + f.name))</b>"
                if let file = f.file { b += " <span class=\"muted\"><code>\(h(file))\(f.line.map { ":\($0)" } ?? "")</code></span>" }
                if let m = f.failureText { b += "<pre>\(h(String(m.prefix(4000))))</pre>" }
                b += "</div>\n"
            }
        }
        b += "<h2>All tests (\(r.total))</h2>\n<table><tr><th>Test</th><th>File</th><th style=\"text-align:right\">Duration</th></tr>\n"
        for e in r.entries {
            b += "<tr><td>\(dot(e.status))\(h(e.group.isEmpty ? e.name : e.group + " › " + e.name))</td><td class=\"muted\"><code>\(h(e.file ?? ""))</code></td><td class=\"num\">\(seconds(e.durationMs))</td></tr>\n"
        }
        b += "</table>\n<footer>Command: <code>\(h(r.command))</code><br>Generated by TestDeck on \(dateText(r.generatedAt))</footer>"
        return page("\(r.project) — \(runStatusWord(r.status))", b)
    }

    static func html(_ c: RunComparison) -> String {
        var b = "<h1>\(h(c.head.project)) — comparison</h1>\n"
        b += "<div class=\"sub\">\(h(dateText(c.base.startedAt))) → \(h(dateText(c.head.startedAt)))</div>\n"
        b += "<table><tr><th></th><th>Before</th><th>After</th></tr>"
        func row(_ label: String, _ a: String, _ z: String) { b += "<tr><td class=\"muted\">\(h(label))</td><td>\(h(a))</td><td>\(h(z))</td></tr>" }
        row("Scope", c.base.title, c.head.title)
        row("Result", runStatusWord(c.base.status), runStatusWord(c.head.status))
        row("Tests", "\(c.base.total)", "\(c.head.total)")
        row("Failed", "\(c.base.failed)", "\(c.head.failed)")
        row("Duration", seconds(c.base.durationMs), seconds(c.head.durationMs))
        if c.base.lineCoverage != nil || c.head.lineCoverage != nil { row("Line coverage", percent(c.base.lineCoverage), percent(c.head.lineCoverage)) }
        if c.base.gitBranch != nil || c.head.gitBranch != nil { row("Branch", c.base.gitBranch ?? "—", c.head.gitBranch ?? "—") }
        if c.base.gitSha != nil || c.head.gitSha != nil {
            row("Commit", c.base.gitSha.map { String($0.prefix(12)) } ?? "—", c.head.gitSha.map { String($0.prefix(12)) } ?? "—")
        }
        b += "</table>\n<div class=\"tiles\" style=\"margin-top:16px\">"
        b += tile("\(c.newFailures.count)", "New failures") + tile("\(c.fixed.count)", "Fixed") + tile("\(c.stillFailing.count)", "Still failing")
        b += tile("\(c.added.count)", "Added") + tile("\(c.removed.count)", "Removed") + tile("\(c.slower.count)", "Slower")
        b += "</div>\n"
        func section(_ title: String, _ list: [RunComparison.Change], durations: Bool = false) {
            guard !list.isEmpty else { return }
            b += "<h2>\(h(title)) (\(list.count))</h2><table>\n"
            for ch in list {
                let right = durations ? "\(seconds(ch.beforeMs)) → \(seconds(ch.afterMs))" : "\(statusWord(ch.before)) → \(statusWord(ch.after))"
                b += "<tr><td>\(dot(ch.after ?? ch.before))\(h(ch.group.isEmpty ? ch.name : ch.group + " › " + ch.name))"
                if let m = ch.message, ch.after?.isFailure == true { b += "<pre>\(h(String(m.prefix(600))))</pre>" }
                b += "</td><td class=\"num\">\(h(right))</td></tr>\n"
            }
            b += "</table>\n"
        }
        section("New failures", c.newFailures)
        section("Fixed", c.fixed)
        section("Still failing", c.stillFailing)
        section("Added tests", c.added)
        section("Removed tests", c.removed)
        section("Slower", c.slower, durations: true)
        section("Faster", c.faster, durations: true)
        b += "<footer>Generated by TestDeck on \(dateText(c.head.generatedAt))</footer>"
        return page("\(c.head.project) — comparison", b)
    }
}
