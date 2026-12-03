import Foundation
import GRDB

/// A stored coverage report (one per run that collected coverage).
public struct CoverageSummary: Codable, Sendable, Identifiable, Equatable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var runId: String
    public var projectId: Int64
    public var format: String
    /// "xdebug" / "pcov" when known.
    public var driver: String?
    public var createdAt: Date
    public var linesTotal: Int
    public var linesCovered: Int
    public var methodsTotal: Int?
    public var methodsCovered: Int?
    public var branchesTotal: Int?
    public var branchesCovered: Int?
    /// "php" (PHPUnit / Pest runs) or "js" (Vitest / Jest runs).
    public var language: String = "php"

    public static let databaseTableName = "coverage_report"

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var lineRate: Double? { linesTotal > 0 ? Double(linesCovered) / Double(linesTotal) : nil }
    public var methodRate: Double? {
        guard let t = methodsTotal, let c = methodsCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
    public var branchRate: Double? {
        guard let t = branchesTotal, let c = branchesCovered, t > 0 else { return nil }
        return Double(c) / Double(t)
    }
}

struct CoverageFileRecord: Codable, FetchableRecord, MutablePersistableRecord {
    var id: Int64?
    var reportId: Int64
    var path: String
    var data: CoverageFile
    static let databaseTableName = "coverage_file"
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct CoverageStore: Sendable {
    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    /// Saves the report of a run (the run must already be in the history).
    @discardableResult
    public func save(_ report: CoverageReport, runId: String, projectId: Int64, driver: String?, language: String = "php",
                     at date: Date = Date()) throws -> CoverageSummary {
        try database.writer.write { db in
            var summary = CoverageSummary(runId: runId, projectId: projectId, format: report.format.rawValue, driver: driver, createdAt: date,
                                          linesTotal: report.linesTotal, linesCovered: report.linesCovered,
                                          methodsTotal: report.methodsTotal, methodsCovered: report.methodsCovered,
                                          branchesTotal: report.branchesTotal, branchesCovered: report.branchesCovered,
                                          language: language)
            try summary.insert(db)
            for f in report.files {
                var r = CoverageFileRecord(reportId: summary.id!, path: f.path, data: f)
                try r.insert(db)
            }
            return summary
        }
    }

    /// Newest first.
    public func summaries(projectId: Int64, language: String = "php", limit: Int = 200) throws -> [CoverageSummary] {
        try database.reader.read { db in
            try CoverageSummary.filter(Column("projectId") == projectId && Column("language") == language)
                .order(Column("createdAt").desc).limit(limit).fetchAll(db)
        }
    }

    /// Newest first, one language: PHP and JavaScript coverage are separate trends.
    public func observeSummaries(projectId: Int64, language: String = "php") -> AsyncValueObservation<[CoverageSummary]> {
        ValueObservation.tracking { db in
            try CoverageSummary.filter(Column("projectId") == projectId && Column("language") == language)
                .order(Column("createdAt").desc).limit(200).fetchAll(db)
        }
        .values(in: database.reader)
    }

    public func report(for summary: CoverageSummary) throws -> CoverageReport {
        try database.reader.read { db in
            let files = try CoverageFileRecord.filter(Column("reportId") == summary.id).fetchAll(db).map(\.data)
            return CoverageReport(format: CoverageReport.Format(rawValue: summary.format) ?? .clover, generatedAt: summary.createdAt, files: files)
        }
    }

    public func summary(runId: String) throws -> CoverageSummary? {
        try database.reader.read { db in try CoverageSummary.filter(Column("runId") == runId).fetchOne(db) }
    }
}
