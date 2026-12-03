import Foundation
import GRDB

/// TestDeck's SQLite database (GRDB). Migrations are versioned and never edited once released:
/// changes go in a new migration. See DATA_MODEL.md.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter
    public var reader: any DatabaseReader { writer }

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// The app's database file (WAL mode, concurrent reads).
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try AppDatabase(DatabasePool(path: url.path, configuration: config))
    }

    /// Empty in-memory database, for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_projects") { db in
            try db.create(table: "project_group") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "project") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("groupId", .integer).references("project_group", onDelete: .setNull).indexed()
                t.column("name", .text).notNull()
                t.column("path", .text).notNull().unique()
                t.column("isFavorite", .boolean).notNull().defaults(to: false)
                t.column("colorHex", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("lastOpenedAt", .datetime)
            }
        }

        migrator.registerMigration("v2_execution_profiles") { db in
            try db.create(table: "execution_profile") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("projectId", .integer).notNull().indexed().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("isDefault", .boolean).notNull().defaults(to: false)
                t.column("phpBinary", .text)
                t.column("workingDirectory", .text)
                t.column("environment", .jsonText).notNull().defaults(to: "{}")
                t.column("composeFiles", .jsonText).notNull().defaults(to: "[]")
                t.column("service", .text)
                t.column("container", .text)
                t.column("containerUser", .text)
                t.column("containerPath", .text)
                t.column("timeoutSeconds", .integer)
                t.column("extraArguments", .jsonText).notNull().defaults(to: "[]")
                t.column("preCommands", .jsonText).notNull().defaults(to: "[]")
                t.column("postCommands", .jsonText).notNull().defaults(to: "[]")
                t.column("maxParallel", .integer)
                t.column("createdAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v3_history") { db in
            try db.create(table: "test_run") { t in
                t.primaryKey("id", .text)                       // UUID, also the Runs/<id>/ folder
                t.column("projectId", .integer).notNull().references("project", onDelete: .cascade)
                t.column("profileId", .integer)
                t.column("profileName", .text).notNull()
                t.column("scope", .jsonText).notNull()          // RunScope, to run it again
                t.column("scopeTitle", .text).notNull()
                t.column("isFullRun", .boolean).notNull()
                t.column("status", .text).notNull()             // passed, failed, runnerError, cancelled, timedOut, couldNotRun
                t.column("statusDetail", .text)
                t.column("exitCode", .integer)
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("durationMs", .double)
                t.column("command", .text).notNull()
                t.column("gitBranch", .text)
                t.column("gitSha", .text)
                t.column("gitDirty", .boolean)
                t.column("total", .integer).notNull()
                t.column("passed", .integer).notNull()
                t.column("failed", .integer).notNull()
                t.column("errored", .integer).notNull()
                t.column("skipped", .integer).notNull()
                t.column("incomplete", .integer).notNull()
                t.column("risky", .integer).notNull()
                t.column("outputDirectory", .text)
            }
            try db.create(index: "test_run_project_started", on: "test_run", columns: ["projectId", "startedAt"])
            try db.create(table: "test_result") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("runId", .text).notNull().references("test_run", onDelete: .cascade)
                t.column("testId", .text).notNull()
                t.column("dataset", .text)
                t.column("name", .text).notNull()
                t.column("status", .text).notNull()
                t.column("durationMs", .double)
                t.column("assertions", .integer)
                t.column("message", .text)
                t.column("details", .text)
                t.column("expected", .text)
                t.column("actual", .text)
                t.column("failureType", .text)
                t.column("className", .text)
                t.column("file", .text)
                t.column("line", .integer)
                t.column("isDiscovered", .boolean).notNull()
            }
            try db.create(index: "test_result_run", on: "test_result", columns: ["runId", "status"])
            try db.create(index: "test_result_test", on: "test_result", columns: ["testId", "runId"])
        }

        migrator.registerMigration("v4_run_configurations") { db in
            try db.create(table: "run_configuration") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("projectId", .integer).notNull().indexed().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("profileId", .integer).references("execution_profile", onDelete: .setNull)
                t.column("stopOnFailure", .boolean).notNull().defaults(to: true)
                t.column("steps", .jsonText).notNull()
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }
            try db.alter(table: "test_run") { t in
                t.add(column: "configurationId", .integer)
                t.add(column: "configurationName", .text)
            }
        }

        migrator.registerMigration("v5_coverage") { db in
            try db.create(table: "coverage_report") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("runId", .text).notNull().unique().references("test_run", onDelete: .cascade)
                t.column("projectId", .integer).notNull().references("project", onDelete: .cascade)
                t.column("format", .text).notNull()
                t.column("driver", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("linesTotal", .integer).notNull()
                t.column("linesCovered", .integer).notNull()
                t.column("methodsTotal", .integer)
                t.column("methodsCovered", .integer)
                t.column("branchesTotal", .integer)
                t.column("branchesCovered", .integer)
            }
            try db.create(index: "coverage_report_project", on: "coverage_report", columns: ["projectId", "createdAt"])
            try db.create(table: "coverage_file") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("reportId", .integer).notNull().indexed().references("coverage_report", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("data", .jsonText).notNull()          // CoverageFile
            }
            try db.alter(table: "project") { t in
                t.add(column: "coverageThreshold", .double)     // minimum line coverage, 0…1
            }
            try db.alter(table: "run_configuration") { t in
                t.add(column: "collectCoverage", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v6_quality") { db in
            try db.create(table: "quality_run") { t in
                t.primaryKey("id", .text)                        // UUID
                t.column("projectId", .integer).notNull().references("project", onDelete: .cascade)
                t.column("tool", .text).notNull()                // "pint"
                t.column("mode", .text).notNull()                // check / fix
                t.column("startedAt", .datetime).notNull()
                t.column("durationMs", .double)
                t.column("status", .text).notNull()              // clean / issues / failed / cancelled
                t.column("detail", .text)                        // why it failed
                t.column("issueCount", .integer).notNull()
                t.column("errorCount", .integer).notNull()
                t.column("profileName", .text)
                t.column("gitBranch", .text)
                t.column("gitSha", .text)
                t.column("report", .jsonText)                    // PintReport
            }
            try db.create(index: "quality_run_project", on: "quality_run", columns: ["projectId", "tool", "startedAt"])
        }

        migrator.registerMigration("v7_e2e") { db in
            try db.create(table: "e2e_run") { t in
                t.primaryKey("id", .text)                        // UUID
                t.column("projectId", .integer).notNull().references("project", onDelete: .cascade)
                t.column("framework", .text).notNull()           // "cypress"
                t.column("scopeTitle", .text).notNull()
                t.column("specs", .jsonText)                     // nil = all specs
                t.column("startedAt", .datetime).notNull()
                t.column("durationMs", .double)
                t.column("status", .text).notNull()              // passed / failed / cancelled / couldNotRun
                t.column("detail", .text)
                t.column("total", .integer).notNull()
                t.column("passed", .integer).notNull()
                t.column("failed", .integer).notNull()
                t.column("pending", .integer).notNull()
                t.column("gitBranch", .text)
                t.column("gitSha", .text)
                t.column("command", .text).notNull()
                t.column("outcomes", .jsonText).notNull()        // [CypressOutcome]
            }
            try db.create(index: "e2e_run_project", on: "e2e_run", columns: ["projectId", "framework", "startedAt"])
        }

        migrator.registerMigration("v8_phpstan") { db in
            try db.alter(table: "quality_run") { t in
                t.add(column: "analysis", .jsonText)             // PHPStanReport (tool "phpstan")
            }
        }

        migrator.registerMigration("v9_quality_gate") { db in
            try db.alter(table: "project") { t in
                t.add(column: "gateRules", .jsonText)            // QualityGateRules; nil = defaults
            }
            try db.alter(table: "test_run") { t in
                t.add(column: "gate", .jsonText)                 // GateResult when a full run ended
            }
        }

        migrator.registerMigration("v10_pipelines") { db in
            try db.alter(table: "run_configuration") { t in
                t.add(column: "applyGate", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v11_js_unit") { db in
            // A report now belongs to a PHP run (test_run) or a Vitest / Jest run (e2e_run):
            // the foreign key on test_run becomes two triggers that keep the cascade.
            try db.create(table: "coverage_report_new") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("runId", .text).notNull().unique()
                t.column("projectId", .integer).notNull().references("project", onDelete: .cascade)
                t.column("format", .text).notNull()
                t.column("driver", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("linesTotal", .integer).notNull()
                t.column("linesCovered", .integer).notNull()
                t.column("methodsTotal", .integer)
                t.column("methodsCovered", .integer)
                t.column("branchesTotal", .integer)
                t.column("branchesCovered", .integer)
                t.column("language", .text).notNull().defaults(to: "php")   // php / js
            }
            try db.execute(sql: """
                INSERT INTO coverage_report_new (id, runId, projectId, format, driver, createdAt, linesTotal, linesCovered,
                                                 methodsTotal, methodsCovered, branchesTotal, branchesCovered)
                SELECT id, runId, projectId, format, driver, createdAt, linesTotal, linesCovered,
                       methodsTotal, methodsCovered, branchesTotal, branchesCovered FROM coverage_report
                """)
            try db.drop(table: "coverage_report")
            try db.rename(table: "coverage_report_new", to: "coverage_report")
            try db.create(index: "coverage_report_project", on: "coverage_report", columns: ["projectId", "language", "createdAt"])
            try db.execute(sql: """
                CREATE TRIGGER coverage_report_test_run_delete AFTER DELETE ON test_run
                BEGIN DELETE FROM coverage_report WHERE runId = OLD.id; END;
                CREATE TRIGGER coverage_report_e2e_run_delete AFTER DELETE ON e2e_run
                BEGIN DELETE FROM coverage_report WHERE runId = OLD.id; END;
                """)
        }

        migrator.registerMigration("v12_full_configuration_runs") { db in
            // Runs of a configuration that ran every test (one tests step on all tests, no
            // filter) are full runs too: before, only "Run All" counted for the gate.
            let narrowing = RunConfiguration.Step.narrowingOptions
                .map { "command NOT LIKE '%\($0) %' AND command NOT LIKE '%\($0)=%'" }
                .joined(separator: " AND ")
            try db.execute(sql: """
                UPDATE test_run SET isFullRun = 1
                WHERE isFullRun = 0 AND configurationId IS NOT NULL AND scope = '{"all":{}}' AND instr(command, char(10)) = 0
                  AND \(narrowing)
                """)
        }

        migrator.registerMigration("v13_test_tags") { db in
            // Tags the user puts on Test Explorer nodes (any runner); a tag on a folder covers
            // the tests added later too, so members are node ids, not test ids.
            try db.create(table: "test_tag") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("projectId", .integer).notNull().indexed().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("colorHex", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "test_tag_member") { t in
                t.column("tagId", .integer).notNull().references("test_tag", onDelete: .cascade)
                t.column("nodeId", .text).notNull()
                t.primaryKey(["tagId", "nodeId"])
            }
        }

        return migrator
    }
}
