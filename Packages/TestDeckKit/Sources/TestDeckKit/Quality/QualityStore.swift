import Foundation
import GRDB

/// One execution of a code quality tool.
public struct QualityRun: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public enum Status: String, Codable, Sendable {
        /// Nothing to fix.
        case clean
        /// Files to fix / fixed, or files with errors.
        case issues
        /// The tool could not run or gave no report.
        case failed
        case cancelled
    }

    public var id: String
    public var projectId: Int64
    public var tool: String
    public var mode: PintReport.Mode
    public var startedAt: Date
    public var durationMs: Double?
    public var status: Status
    public var detail: String?
    public var issueCount: Int
    public var errorCount: Int
    public var profileName: String?
    public var gitBranch: String?
    public var gitSha: String?
    public var report: PintReport?
    /// PHPStan's result (tool "phpstan").
    public var analysis: PHPStanReport?

    public static let databaseTableName = "quality_run"

    public init(id: String = UUID().uuidString, projectId: Int64, tool: String = "pint", mode: PintReport.Mode, startedAt: Date,
                durationMs: Double?, status: Status, detail: String? = nil, profileName: String?, gitBranch: String? = nil,
                gitSha: String? = nil, report: PintReport?, analysis: PHPStanReport? = nil) {
        self.id = id
        self.projectId = projectId
        self.tool = tool
        self.mode = mode
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.status = status
        self.detail = detail
        self.issueCount = report?.files.count ?? analysis?.issues.count ?? 0
        self.errorCount = report?.errors.count ?? analysis?.generalErrors.count ?? 0
        self.profileName = profileName
        self.gitBranch = gitBranch
        self.gitSha = gitSha
        self.report = report
        self.analysis = analysis
    }
}

public struct QualityStore: Sendable {
    public let database: AppDatabase
    /// Runs kept per project and tool.
    public var keep = 100

    public init(database: AppDatabase) {
        self.database = database
    }

    public func save(_ run: QualityRun) throws {
        try database.writer.write { db in
            try run.insert(db)
            let old = try QualityRun.filter(Column("projectId") == run.projectId && Column("tool") == run.tool)
                .order(Column("startedAt").desc).limit(-1, offset: keep).fetchAll(db)
            for r in old { try r.delete(db) }
        }
    }

    /// Newest first.
    public func runs(projectId: Int64, tool: String = "pint", limit: Int = 50) throws -> [QualityRun] {
        try database.reader.read { db in
            try QualityRun.filter(Column("projectId") == projectId && Column("tool") == tool)
                .order(Column("startedAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// The latest run of a tool that produced a report (full analysis), to compare with.
    public func latestComplete(projectId: Int64, tool: String) throws -> QualityRun? {
        try database.reader.read { db in
            try QualityRun.filter(Column("projectId") == projectId && Column("tool") == tool
                                  && [QualityRun.Status.clean.rawValue, QualityRun.Status.issues.rawValue].contains(Column("status")))
                .order(Column("startedAt").desc).fetchOne(db)
        }
    }

    /// The latest check (not fix) of a tool, live.
    public func observeLatestCheck(projectId: Int64, tool: String = "pint") -> AsyncValueObservation<QualityRun?> {
        ValueObservation.tracking { db in
            try QualityRun.filter(Column("projectId") == projectId && Column("tool") == tool && Column("mode") == PintReport.Mode.check.rawValue)
                .order(Column("startedAt").desc).fetchOne(db)
        }
        .values(in: database.reader)
    }
}
