import Foundation
import TestDeckKit

/// The Quality Gate of the project: the last full run, the coverage of full runs, the latest
/// PHPStan analysis and Pint check, the latest Cypress and Vitest / Jest results.
extension ProjectSession {
    /// `lastFullRun`: the run just finished (saved with its gate) or the latest in the history.
    /// `coverage`: that run's coverage when it measured it (not stored yet); otherwise the
    /// latest stored full run's.
    func qualityGate(lastFullRun: RunRecord?, coverage: Double? = nil) -> GateResult {
        let fullRuns = (try? historyStore?.runs(projectId: projectID).filter(\.isFullRun)) ?? []
        let fullIDs = Set(fullRuns.map(\.id))
        let stored = QualityGate.fullRunCoverage(coverageSummaries) { fullIDs.contains($0) }
        // A run just finished is judged before its coverage report is stored.
        let (latest, previous) = coverage.map { ($0, stored.latest) } ?? stored
        let run = lastFullRun ?? fullRuns.first
        let inputs = QualityGateInputs(
            tests: run.map(QualityGateInputs.Tests.init),
            coverage: latest, previousCoverage: previous, coverageThreshold: coverageThreshold,
            phpstan: hasPHPStan ? (latestPHPStan.map { .run($0) } ?? .notRun) : nil,
            pint: hasPint ? (latestPintCheck.map { .run($0) } ?? .notRun) : nil,
            e2eFailures: cypress == nil && playwright == nil ? nil
                : (cypressResults.values.filter { $0.status == .failed }.count + playwrightResults.values.filter { $0.status == .failed }.count),
            e2eHasResults: !cypressResults.isEmpty || !playwrightResults.isEmpty)
        var withJS = inputs
        withJS.hasPHPTests = catalog?.runner != nil || !fullRuns.isEmpty
        if let jsUnit {
            withJS.jsFailures = jsUnitResults.values.filter { $0.status == .failed }.count
            withJS.jsHasResults = !jsUnitResults.isEmpty
            withJS.jsRunner = jsUnit.framework.displayName
        }
        return QualityGate.evaluate(gateRules, withJS)
    }
}
