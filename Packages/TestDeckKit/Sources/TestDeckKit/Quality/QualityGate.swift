import DeckLocalization
import Foundation

/// Rules a project must meet to be "ready": the gate is green only when every enabled rule
/// with data passes. The minimum coverage is the project's coverage threshold.
public struct QualityGateRules: Codable, Sendable, Hashable {
    public var noFailingTests = true
    /// Line coverage at least the project's threshold (when one is set).
    public var minimumCoverage = true
    /// Coverage of the last full run not lower than the previous full run's.
    public var coverageNotDropping = true
    /// Points of coverage (0…1) a drop may lose before it counts: 0.001 = 0.1%.
    public var coverageTolerance = 0.001
    /// The latest PHPStan analysis has no errors that were not in the previous one.
    public var noNewPHPStanErrors = true
    public var pintClean = true
    public var noFailingE2E = true
    /// No failing Vitest / Jest test in the latest results.
    public var noFailingJSTests = true
    /// Last full run no longer than this; nil = no limit.
    public var maxDurationSeconds: Double?

    public init() {}

    /// Missing keys take the default: rules saved by an older version gain the new rules on.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = QualityGateRules()
        noFailingTests = try c.decodeIfPresent(Bool.self, forKey: .noFailingTests) ?? d.noFailingTests
        minimumCoverage = try c.decodeIfPresent(Bool.self, forKey: .minimumCoverage) ?? d.minimumCoverage
        coverageNotDropping = try c.decodeIfPresent(Bool.self, forKey: .coverageNotDropping) ?? d.coverageNotDropping
        coverageTolerance = try c.decodeIfPresent(Double.self, forKey: .coverageTolerance) ?? d.coverageTolerance
        noNewPHPStanErrors = try c.decodeIfPresent(Bool.self, forKey: .noNewPHPStanErrors) ?? d.noNewPHPStanErrors
        pintClean = try c.decodeIfPresent(Bool.self, forKey: .pintClean) ?? d.pintClean
        noFailingE2E = try c.decodeIfPresent(Bool.self, forKey: .noFailingE2E) ?? d.noFailingE2E
        noFailingJSTests = try c.decodeIfPresent(Bool.self, forKey: .noFailingJSTests) ?? d.noFailingJSTests
        maxDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .maxDurationSeconds)
    }

    public static let defaults = QualityGateRules()
}

/// What the gate looks at.
public struct QualityGateInputs: Sendable {
    public struct Tests: Sendable {
        public var status: RunRecord.Status
        public var failures: Int
        public var total: Int
        public var durationMs: Double?
        public var date: Date

        public init(status: RunRecord.Status, failures: Int, total: Int, durationMs: Double?, date: Date) {
            self.status = status
            self.failures = failures
            self.total = total
            self.durationMs = durationMs
            self.date = date
        }

        public init(_ run: RunRecord) {
            self.init(status: run.status, failures: run.failures, total: run.total, durationMs: run.durationMs, date: run.startedAt)
        }
    }

    /// A code quality tool: nil = not installed (the rule does not apply).
    public enum Tool: Sendable {
        case notRun
        case run(QualityRun)
    }

    /// The project has PHP tests: without them (a JavaScript-only project) the rules on the
    /// last full run and its coverage do not apply.
    public var hasPHPTests = true
    /// Last full run.
    public var tests: Tests?
    /// Line coverage of the last full run with coverage, and of the one before it.
    public var coverage: Double?
    public var previousCoverage: Double?
    public var coverageThreshold: Double?
    public var phpstan: Tool?
    public var pint: Tool?
    /// Failed Cypress tests in their latest results; nil = no E2E suite.
    public var e2eFailures: Int?
    public var e2eHasResults = false
    /// Failed Vitest / Jest tests in their latest results; nil = no JavaScript unit tests.
    public var jsFailures: Int?
    public var jsHasResults = false
    /// "Vitest" / "Jest", for the check's text.
    public var jsRunner = "JS"

    public init(tests: Tests? = nil, coverage: Double? = nil, previousCoverage: Double? = nil, coverageThreshold: Double? = nil,
                phpstan: Tool? = nil, pint: Tool? = nil, e2eFailures: Int? = nil, e2eHasResults: Bool = false) {
        self.tests = tests
        self.coverage = coverage
        self.previousCoverage = previousCoverage
        self.coverageThreshold = coverageThreshold
        self.phpstan = phpstan
        self.pint = pint
        self.e2eFailures = e2eFailures
        self.e2eHasResults = e2eHasResults
    }
}

public struct GateCheck: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case tests, coverage, coverageTrend, phpstan, pint, e2e, jsUnit, duration
    }

    public enum Status: String, Codable, Sendable {
        case passed, failed
        /// Enabled, but there is nothing to judge yet (never run, or the tool could not run).
        case missing
    }

    public var kind: Kind
    public var status: Status
    public var title: String
    public var detail: String

    public var id: Kind { kind }
}

/// The gate at a moment: one check per enabled rule that applies to the project.
public struct GateResult: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case passed, failed
        /// Nothing failed, but some checks have no data yet.
        case incomplete
    }

    public var checks: [GateCheck]
    public var evaluatedAt: Date

    public var status: Status {
        if checks.contains(where: { $0.status == .failed }) { return .failed }
        if checks.contains(where: { $0.status == .missing }) || checks.isEmpty { return .incomplete }
        return .passed
    }

    public var failedChecks: [GateCheck] { checks.filter { $0.status == .failed } }
}

public enum QualityGate {
    /// Line coverage of the latest full run with coverage and of the one before it.
    /// Partial runs are left out: their reports count every untouched file at 0%.
    public static func fullRunCoverage(_ summaries: [CoverageSummary], isFullRun: (String) -> Bool) -> (latest: Double?, previous: Double?) {
        let full = summaries.sorted { $0.createdAt > $1.createdAt }.filter { isFullRun($0.runId) }
        return (full.first?.lineRate, full.dropFirst().first?.lineRate)
    }

    public static func evaluate(_ rules: QualityGateRules, _ input: QualityGateInputs, at date: Date = Date()) -> GateResult {
        var checks: [GateCheck] = []
        func add(_ kind: GateCheck.Kind, _ status: GateCheck.Status, _ title: String, _ detail: String) {
            checks.append(GateCheck(kind: kind, status: status, title: title, detail: detail))
        }

        if rules.noFailingTests, input.hasPHPTests {
            let title = tr("No failing tests")
            if let t = input.tests {
                switch t.status {
                case .passed, .failed:
                    t.failures == 0
                        ? add(.tests, .passed, title, tr("All {1} tests passed in the last full run", "\(t.total)"))
                        : add(.tests, .failed, title, tr("{1} of {2} failed in the last full run", "\(t.failures)", "\(t.total)"))
                case .runnerError: add(.tests, .failed, title, tr("The last full run ended with a runner error"))
                case .timedOut: add(.tests, .failed, title, tr("The last full run timed out"))
                case .cancelled, .couldNotRun: add(.tests, .missing, title, tr("The last full run did not complete"))
                }
            } else {
                add(.tests, .missing, title, tr("Run all the tests once"))
            }
        }

        if rules.minimumCoverage, input.hasPHPTests, let threshold = input.coverageThreshold {
            let title = tr("Coverage at least {1}", "\(percent(threshold))")
            if let c = input.coverage {
                c + 1e-9 >= threshold
                    ? add(.coverage, .passed, title, tr("{1} in the last full run with coverage", "\(percent(c))"))
                    : add(.coverage, .failed, title, "\(percent(c)): \(percent(threshold - c)) short")
            } else {
                add(.coverage, .missing, title, tr("Run all the tests with coverage"))
            }
        }

        if rules.coverageNotDropping, input.hasPHPTests, input.coverage != nil || input.previousCoverage != nil {
            let title = tr("Coverage not dropping")
            if let c = input.coverage, let p = input.previousCoverage {
                c + rules.coverageTolerance + 1e-9 >= p
                    ? add(.coverageTrend, .passed, title, c >= p ? "\(percent(p)) → \(percent(c))" : tr("{1} → {2}, within the tolerance", "\(percent(p))", "\(percent(c))"))
                    : add(.coverageTrend, .failed, title, "\(percent(p)) → \(percent(c))")
            } else {
                add(.coverageTrend, .missing, title, tr("Needs two full runs with coverage"))
            }
        }

        if rules.noNewPHPStanErrors, let tool = input.phpstan {
            let title = tr("No new PHPStan errors")
            switch tool {
            case .notRun: add(.phpstan, .missing, title, tr("Run the analysis on the Quality page"))
            case .run(let run):
                switch run.status {
                case .failed, .cancelled: add(.phpstan, .missing, title, tr("The last analysis did not complete"))
                case .clean: add(.phpstan, .passed, title, tr("No errors"))
                case .issues:
                    if let c = run.analysis?.comparison {
                        c.newCount == 0
                            ? add(.phpstan, .passed, title, trCount(run.issueCount, one: "{1} known error, none new", other: "{1} known errors, none new"))
                            : add(.phpstan, .failed, title, tr("{1} new since the previous analysis", "\(c.newCount)"))
                    } else {
                        add(.phpstan, .failed, title, trCount(run.issueCount, one: "{1} error in the first analysis (add a baseline to accept it)", other: "{1} errors in the first analysis (add a baseline to accept them)"))
                    }
                }
            }
        }

        if rules.pintClean, let tool = input.pint {
            let title = tr("Code style clean (Pint)")
            switch tool {
            case .notRun: add(.pint, .missing, title, tr("Check the style on the Quality page"))
            case .run(let run):
                switch run.status {
                case .clean: add(.pint, .passed, title, tr("Nothing to fix"))
                case .issues: add(.pint, .failed, title, run.issueCount == 1 ? tr("1 file to fix") : tr("{1} files to fix", "\(run.issueCount)"))
                case .failed, .cancelled: add(.pint, .missing, title, tr("The last check did not complete"))
                }
            }
        }

        if rules.noFailingE2E, let failures = input.e2eFailures {
            let title = tr("No failing E2E tests")
            if !input.e2eHasResults {
                add(.e2e, .missing, title, tr("Run the E2E tests"))
            } else {
                failures == 0
                    ? add(.e2e, .passed, title, tr("No failures in the latest results"))
                    : add(.e2e, .failed, title, tr("{1} failing in the latest results", "\(failures)"))
            }
        }

        if rules.noFailingJSTests, let failures = input.jsFailures {
            let title = tr("No failing JS tests")
            if !input.jsHasResults {
                add(.jsUnit, .missing, title, tr("Run the {1} tests", "\(input.jsRunner)"))
            } else {
                failures == 0
                    ? add(.jsUnit, .passed, title, tr("No {1} failures in the latest results", "\(input.jsRunner)"))
                    : add(.jsUnit, .failed, title, trCount(failures, one: "{1} {2} test failing in the latest results", other: "{1} {2} tests failing in the latest results", input.jsRunner))
            }
        }

        if let limit = rules.maxDurationSeconds, input.hasPHPTests {
            let title = tr("Full run under {1}", "\(seconds(limit * 1000))")
            if let ms = input.tests?.durationMs {
                ms <= limit * 1000
                    ? add(.duration, .passed, title, tr("Took {1}", "\(seconds(ms))"))
                    : add(.duration, .failed, title, tr("Took {1}", "\(seconds(ms))"))
            } else {
                add(.duration, .missing, title, tr("Run all the tests once"))
            }
        }
        return GateResult(checks: checks, evaluatedAt: date)
    }

    static func percent(_ v: Double) -> String {
        let p = (v * 1000).rounded() / 10
        return p.rounded() == p ? "\(Int(p))%" : String(format: "%.1f%%", p)
    }

    static func seconds(_ ms: Double) -> String {
        let s = ms / 1000
        if s < 60 { return String(format: s < 10 ? "%.1f s" : "%.0f s", s) }
        let m = Int(s) / 60, r = Int(s) % 60
        return r == 0 ? tr("{1} min", "\(m)") : tr("{1} min {2} s", "\(m)", "\(r)")
    }
}
