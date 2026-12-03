import Foundation
import GRDB

/// A finished run as stored in the history.
public struct RunRecord: Codable, Sendable, Identifiable, Hashable, FetchableRecord, PersistableRecord {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case passed, failed, runnerError, cancelled, timedOut, couldNotRun
    }

    public var id: String
    public var projectId: Int64
    public var profileId: Int64?
    public var profileName: String
    public var scope: RunScope
    public var scopeTitle: String
    /// "All tests": the dashboard distinguishes complete runs from partial ones.
    public var isFullRun: Bool
    public var status: Status
    public var statusDetail: String?
    public var exitCode: Int?
    public var startedAt: Date
    public var finishedAt: Date?
    public var durationMs: Double?
    public var command: String
    public var gitBranch: String?
    public var gitSha: String?
    public var gitDirty: Bool?
    public var total: Int
    public var passed: Int
    public var failed: Int
    public var errored: Int
    public var skipped: Int
    public var incomplete: Int
    public var risky: Int
    /// Raw output folder (`Runs/<id>/`).
    public var outputDirectory: String?
    /// Set when the run came from a saved configuration ("Run Again" runs it again).
    public var configurationId: Int64?
    public var configurationName: String?
    /// The Quality Gate when this full run ended (nil for partial runs and older runs).
    public var gate: GateResult?

    public static let databaseTableName = "test_run"

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.status == b.status && a.total == b.total }
    public func hash(into h: inout Hasher) { h.combine(id) }

    public init(id: String, projectId: Int64, profileId: Int64?, profileName: String, scope: RunScope, status: Status,
                statusDetail: String? = nil, exitCode: Int? = nil, startedAt: Date, finishedAt: Date?, durationMs: Double?,
                command: String, gitBranch: String? = nil, gitSha: String? = nil, gitDirty: Bool? = nil,
                outcomes: [TestOutcome], outputDirectory: String? = nil,
                configurationId: Int64? = nil, configurationName: String? = nil, scopeTitle: String? = nil, gate: GateResult? = nil,
                coversAllTests: Bool? = nil) {
        self.id = id
        self.projectId = projectId
        self.profileId = profileId
        self.profileName = profileName
        self.scope = scope
        self.scopeTitle = scopeTitle ?? scope.title
        // Every test ran: "Run All", or a configuration whose tests step runs every test.
        isFullRun = coversAllTests ?? (scope == .all && configurationId == nil)
        self.configurationId = configurationId
        self.configurationName = configurationName
        self.status = status
        self.statusDetail = statusDetail
        self.exitCode = exitCode
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.durationMs = durationMs
        self.command = command
        self.gitBranch = gitBranch
        self.gitSha = gitSha
        self.gitDirty = gitDirty
        total = outcomes.count
        passed = outcomes.filter { $0.status == .passed }.count
        failed = outcomes.filter { $0.status == .failed }.count
        errored = outcomes.filter { $0.status == .error }.count
        skipped = outcomes.filter { $0.status == .skipped }.count
        incomplete = outcomes.filter { $0.status == .incomplete }.count
        risky = outcomes.filter { $0.status == .risky }.count
        self.outputDirectory = outputDirectory
        self.gate = gate
    }

    public var failures: Int { failed + errored }

    /// Maps the collector's final status.
    public static func status(from s: RunOutputCollector.Status) -> (Status, detail: String?, exitCode: Int?) {
        switch s {
        case .passed: (.passed, nil, 0)
        case .failed(let c): (.failed, nil, Int(c))
        case .runnerError(let c): (.runnerError, nil, Int(c))
        case .cancelled: (.cancelled, nil, nil)
        case .timedOut: (.timedOut, nil, nil)
        case .couldNotRun(let m): (.couldNotRun, m, nil)
        case .queued, .running: (.cancelled, "Interrupted", nil)
        }
    }
    public var shortSHA: String? { gitSha.map { String($0.prefix(7)) } }

    public enum Columns {
        public static let projectId = Column(CodingKeys.projectId)
        public static let startedAt = Column(CodingKeys.startedAt)
        public static let status = Column(CodingKeys.status)
        public static let gitBranch = Column(CodingKeys.gitBranch)
    }
}

/// One stored test result (`test_result`).
struct ResultRecord: Codable, FetchableRecord, MutablePersistableRecord {
    var id: Int64?
    var runId: String
    var testId: String
    var dataset: String?
    var name: String
    var status: String
    var durationMs: Double?
    var assertions: Int?
    var message: String?
    var details: String?
    var expected: String?
    var actual: String?
    var failureType: String?
    var className: String?
    var file: String?
    var line: Int?
    var isDiscovered: Bool

    static let databaseTableName = "test_result"

    init(runId: String, _ o: TestOutcome) {
        self.runId = runId
        testId = o.testId
        dataset = o.dataset
        name = o.name
        status = o.status.rawValue
        durationMs = o.durationMs
        assertions = o.assertions
        message = o.message
        details = o.details
        expected = o.expected
        actual = o.actual
        failureType = o.failureType
        className = o.className
        file = o.file
        line = o.line
        isDiscovered = o.isDiscovered
    }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var outcome: TestOutcome {
        TestOutcome(testId: testId, isDiscovered: isDiscovered, name: name, dataset: dataset, className: className,
                    file: file, line: line, status: TestStatus(rawValue: status) ?? .notRun, durationMs: durationMs,
                    assertions: assertions, message: message, details: details, expected: expected, actual: actual,
                    failureType: failureType)
    }
}

/// Filters of the History page.
public struct HistoryFilter: Sendable, Equatable {
    public var since: Date?
    public var branch: String?
    public var statuses: Set<RunRecord.Status> = []
    /// Matches scope, profile, commit or branch.
    public var text: String = ""
    public var limit = 500

    public init(since: Date? = nil, branch: String? = nil, statuses: Set<RunRecord.Status> = [], text: String = "") {
        self.since = since
        self.branch = branch
        self.statuses = statuses
        self.text = text
    }
}

/// Persistence of runs and results (spec §18).
public struct HistoryStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    /// Saves a finished run with its results, then applies retention (keeps the newest
    /// `keepRuns` runs of the project). Returns the output folders of deleted runs, so the
    /// caller can remove them from disk.
    @discardableResult
    public func save(_ run: RunRecord, outcomes: [TestOutcome], keepRuns: Int = 200) throws -> [String] {
        try database.writer.write { db in
            try run.insert(db)
            for o in outcomes {
                var r = ResultRecord(runId: run.id, o)
                try r.insert(db)
            }
            let old = try RunRecord.filter(RunRecord.Columns.projectId == run.projectId)
                .order(RunRecord.Columns.startedAt.desc)
                .limit(Int.max, offset: max(keepRuns, 1))
                .fetchAll(db)
            for r in old { try r.delete(db) }
            return old.compactMap(\.outputDirectory)
        }
    }

    public func run(id: String) throws -> RunRecord? {
        try database.reader.read { db in try RunRecord.fetchOne(db, key: id) }
    }

    public func runs(projectId: Int64, filter: HistoryFilter = HistoryFilter()) throws -> [RunRecord] {
        try database.reader.read { db in
            var request = RunRecord.filter(RunRecord.Columns.projectId == projectId)
            if let since = filter.since { request = request.filter(RunRecord.Columns.startedAt >= since) }
            if let branch = filter.branch { request = request.filter(RunRecord.Columns.gitBranch == branch) }
            if !filter.statuses.isEmpty { request = request.filter(filter.statuses.map(\.rawValue).contains(RunRecord.Columns.status)) }
            var runs = try request.order(RunRecord.Columns.startedAt.desc).limit(filter.limit).fetchAll(db)
            let q = filter.text.trimmingCharacters(in: .whitespaces).lowercased()
            if !q.isEmpty {
                runs = runs.filter { r in
                    [r.scopeTitle, r.profileName, r.gitSha ?? "", r.gitBranch ?? "", r.command].contains { $0.lowercased().contains(q) }
                }
            }
            return runs
        }
    }

    public func observeRuns(projectId: Int64) -> AsyncValueObservation<[RunRecord]> {
        ValueObservation.tracking { db in
            try RunRecord.filter(RunRecord.Columns.projectId == projectId).order(RunRecord.Columns.startedAt.desc).limit(500).fetchAll(db)
        }
        .values(in: database.reader)
    }

    public func branches(projectId: Int64) throws -> [String] {
        try database.reader.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT gitBranch FROM test_run WHERE projectId = ? AND gitBranch IS NOT NULL ORDER BY gitBranch",
                                arguments: [projectId])
        }
    }

    public func outcomes(runId: String) throws -> [TestOutcome] {
        try database.reader.read { db in
            try ResultRecord.filter(Column("runId") == runId).order(Column("id")).fetchAll(db).map(\.outcome)
        }
    }

    /// Latest stored result of every test case (per data set) of a project: restores the
    /// Test Explorer after a restart.
    public func latestOutcomes(projectId: Int64) throws -> [TestOutcome] {
        try database.reader.read { db in
            try ResultRecord.fetchAll(db, sql: """
                SELECT * FROM (
                    SELECT r.*, ROW_NUMBER() OVER (PARTITION BY r.testId, COALESCE(r.dataset, '') ORDER BY t.startedAt DESC, r.id DESC) AS rn
                    FROM test_result r JOIN test_run t ON t.id = r.runId
                    WHERE t.projectId = ? AND r.status NOT IN ('notRun', 'queued', 'running')
                ) WHERE rn = 1
                """, arguments: [projectId]).map(\.outcome)
        }
    }

    /// Tests failing in `runId` whose previous result (in an earlier run of the project) passed:
    /// regressions introduced since then.
    public func regressions(runId: String) throws -> [TestOutcome] {
        try database.reader.read { db in
            try ResultRecord.fetchAll(db, sql: """
                SELECT cur.* FROM test_result cur
                JOIN test_run run ON run.id = cur.runId
                WHERE cur.runId = ? AND cur.status IN ('failed', 'error')
                AND (
                    SELECT prev.status FROM test_result prev JOIN test_run pr ON pr.id = prev.runId
                    WHERE prev.testId = cur.testId AND COALESCE(prev.dataset, '') = COALESCE(cur.dataset, '')
                    AND pr.projectId = run.projectId AND pr.startedAt < run.startedAt
                    ORDER BY pr.startedAt DESC LIMIT 1
                ) = 'passed'
                ORDER BY cur.id
                """, arguments: [runId]).map(\.outcome)
        }
    }

    /// Deletes runs (results cascade). Returns their output folders.
    @discardableResult
    public func delete(runIds: [String]) throws -> [String] {
        try database.writer.write { db in
            let runs = try RunRecord.filter(keys: runIds).fetchAll(db)
            for r in runs { try r.delete(db) }
            return runs.compactMap(\.outputDirectory)
        }
    }

    @discardableResult
    public func deleteAll(projectId: Int64) throws -> [String] {
        try database.writer.write { db in
            let runs = try RunRecord.filter(RunRecord.Columns.projectId == projectId).fetchAll(db)
            for r in runs { try r.delete(db) }
            return runs.compactMap(\.outputDirectory)
        }
    }
}

extension TestStatusBoard {
    /// Starts from stored results (latest per test case).
    public mutating func restore(_ outcomes: [TestOutcome]) {
        var results = RunResults(matcher: ResultMatcher(catalog: nil, projectPath: "/"))
        results.restore(outcomes)
        merge(results, runIsOver: true)
    }
}

extension RunResults {
    /// Results loaded from the history.
    mutating func restore(_ list: [TestOutcome]) {
        for o in list { upsertRestored(o) }
    }
}
