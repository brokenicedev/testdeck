import Foundation

/// A run as it is exported: the same shape for PHPUnit / Pest runs and for Cypress,
/// Playwright, Vitest and Jest runs. Secrets in the command line are masked.
public struct RunReport: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        /// Stable test id (+ "#dataset"), the key used to compare two runs.
        public var id: String
        /// Class (PHPUnit) or file (Pest, JavaScript): the JUnit test suite.
        public var group: String
        public var name: String
        public var file: String?
        public var line: Int?
        public var status: TestStatus
        public var durationMs: Double?
        public var message: String?
        public var details: String?

        public init(id: String, group: String, name: String, file: String? = nil, line: Int? = nil, status: TestStatus,
                    durationMs: Double? = nil, message: String? = nil, details: String? = nil) {
            self.id = id
            self.group = group
            self.name = name
            self.file = file
            self.line = line
            self.status = status
            self.durationMs = durationMs
            self.message = message
            self.details = details
        }
    }

    public var project: String
    public var runId: String
    /// "PHPUnit", "Pest", "Cypress", "Playwright", "Vitest", "Jest".
    public var framework: String
    public var title: String
    /// passed / failed / cancelled / timedOut / runnerError / couldNotRun.
    public var status: String
    public var statusDetail: String?
    public var startedAt: Date
    public var durationMs: Double?
    public var environment: String?
    public var gitBranch: String?
    public var gitSha: String?
    public var gitDirty: Bool?
    public var command: String
    public var lineCoverage: Double?
    public var gate: GateResult?
    public var entries: [Entry]
    public var generatedAt: Date

    public var total: Int { entries.count }
    public func count(_ statuses: Set<TestStatus>) -> Int { entries.filter { statuses.contains($0.status) }.count }
    public var passed: Int { count([.passed]) }
    public var failed: Int { count([.failed, .error]) }
    public var skipped: Int { count([.skipped, .incomplete]) }
    public var risky: Int { count([.risky]) }
    public var failures: [Entry] { entries.filter { $0.status.isFailure } }
}

extension RunReport.Entry {
    /// Message, then the stack / location when it adds something.
    public var failureText: String? {
        switch (message, details) {
        case (nil, nil): nil
        case (let m?, nil): m
        case (nil, let d?): d
        case (let m?, let d?): d.contains(m) ? d : m + "\n\n" + d
        }
    }
}

extension RunReport {
    /// A PHPUnit / Pest run from the history.
    public init(project: String, run: RunRecord, outcomes: [TestOutcome], framework: String, lineCoverage: Double? = nil,
                generatedAt: Date = Date()) {
        self.init(project: project, runId: run.id, framework: framework, title: run.scopeTitle, status: run.status.rawValue,
                  statusDetail: run.statusDetail, startedAt: run.startedAt, durationMs: run.durationMs, environment: run.profileName,
                  gitBranch: run.gitBranch, gitSha: run.gitSha, gitDirty: run.gitDirty, command: ReportRedaction.command(run.command),
                  lineCoverage: lineCoverage, gate: run.gate,
                  entries: outcomes.map { o in
                      Entry(id: o.id, group: o.className ?? o.file ?? "", name: o.dataset.map { o.name.contains("with data set") ? o.name : "\(o.name) with data set \($0)" } ?? o.name,
                            file: o.file, line: o.line, status: o.status, durationMs: o.durationMs, message: o.message,
                            details: o.details)
                  },
                  generatedAt: generatedAt)
    }

    /// A Cypress / Playwright / Vitest / Jest run.
    public init(project: String, run: E2ERun, lineCoverage: Double? = nil, generatedAt: Date = Date()) {
        let names = ["cypress": "Cypress", "playwright": "Playwright", "vitest": "Vitest", "jest": "Jest"]
        self.init(project: project, runId: run.id, framework: names[run.framework] ?? run.framework, title: run.scopeTitle,
                  status: run.status.rawValue, statusDetail: run.detail, startedAt: run.startedAt, durationMs: run.durationMs,
                  environment: "This Mac", gitBranch: run.gitBranch, gitSha: run.gitSha, gitDirty: nil,
                  command: ReportRedaction.command(run.command), lineCoverage: lineCoverage, gate: nil,
                  entries: run.outcomes.map { o in
                      Entry(id: o.id, group: o.file, name: o.fullTitle, file: o.file, status: o.testStatus, durationMs: o.durationMs,
                            message: o.message, details: o.details)
                  },
                  generatedAt: generatedAt)
    }
}

/// Masks secret values in exported command lines (`-e DB_PASSWORD=…`, `API_TOKEN=… php …`).
public enum ReportRedaction {
    public static func command(_ command: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|'[^']*'|[^\s]*)"#) else { return command }
        var result = command
        for m in regex.matches(in: command, range: NSRange(command.startIndex..., in: command)).reversed() {
            guard let keyRange = Range(m.range(at: 1), in: command), let valueRange = Range(m.range(at: 2), in: result),
                  EnvFile.isSecret(String(command[keyRange])), !result[valueRange].isEmpty else { continue }
            result.replaceSubrange(valueRange, with: "••••••")
        }
        return result
    }
}

/// Two runs of the same project side by side: what broke, what got fixed, what changed.
public struct RunComparison: Codable, Sendable, Equatable {
    public struct Change: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var group: String
        public var name: String
        public var file: String?
        public var line: Int?
        public var before: TestStatus?
        public var after: TestStatus?
        public var beforeMs: Double?
        public var afterMs: Double?
        public var message: String?
    }

    public var base: RunReport
    public var head: RunReport
    /// Passed (or not failing) in the base, failing in the head.
    public var newFailures: [Change]
    public var fixed: [Change]
    public var stillFailing: [Change]
    /// Only in the head / only in the base.
    public var added: [Change]
    public var removed: [Change]
    /// Passed in both and at least 50% (and 100 ms) slower.
    public var slower: [Change]
    public var faster: [Change]

    public init(base: RunReport, head: RunReport) {
        self.base = base
        self.head = head
        let before = Dictionary(base.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(head.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func change(_ b: RunReport.Entry?, _ a: RunReport.Entry?) -> Change {
            let e = (a ?? b)!
            return Change(id: e.id, group: e.group, name: e.name, file: e.file, line: e.line, before: b?.status, after: a?.status,
                          beforeMs: b?.durationMs, afterMs: a?.durationMs, message: a?.message ?? b?.message)
        }
        var newFailures: [Change] = [], fixed: [Change] = [], still: [Change] = [], added: [Change] = []
        var slower: [Change] = [], faster: [Change] = []
        for a in head.entries {
            guard let b = before[a.id] else {
                added.append(change(nil, a))
                continue
            }
            switch (b.status.isFailure, a.status.isFailure) {
            case (false, true): newFailures.append(change(b, a))
            case (true, false) where a.status == .passed: fixed.append(change(b, a))
            case (true, true): still.append(change(b, a))
            default: break
            }
            if a.status == .passed, b.status == .passed, let x = b.durationMs, let y = a.durationMs, abs(y - x) >= 100 {
                if y >= x * 1.5 { slower.append(change(b, a)) }
                if y * 1.5 <= x { faster.append(change(b, a)) }
            }
        }
        self.newFailures = newFailures
        self.fixed = fixed
        stillFailing = still
        self.added = added
        removed = base.entries.filter { after[$0.id] == nil }.map { change($0, nil) }
        self.slower = slower.sorted { ($0.afterMs ?? 0) - ($0.beforeMs ?? 0) > ($1.afterMs ?? 0) - ($1.beforeMs ?? 0) }
        self.faster = faster.sorted { ($0.beforeMs ?? 0) - ($0.afterMs ?? 0) > ($1.beforeMs ?? 0) - ($1.afterMs ?? 0) }
    }

    public var durationDeltaMs: Double? {
        guard let a = head.durationMs, let b = base.durationMs else { return nil }
        return a - b
    }

    public var coverageDelta: Double? {
        guard let a = head.lineCoverage, let b = base.lineCoverage else { return nil }
        return a - b
    }
}
