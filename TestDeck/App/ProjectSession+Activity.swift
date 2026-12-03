import Foundation
import TestDeckKit

/// What a project is running now, for the sidebar row and the toolbar.
struct RunActivity: Equatable {
    /// "Tests", "Cypress", "Playwright", "Vitest", "PHPStan", "Pint", or the pipeline's name.
    var kind: String
    /// Scope, spec or test in progress.
    var detail: String?
    var done: Int?
    var total: Int?
    var isWaiting = false

    var progressText: String? {
        guard let done, let total, total > 0 else { return nil }
        return "\(min(done, total)) / \(total)"
    }

    var summary: String {
        if isWaiting { return tr("{1} · waiting for the run in progress", "\(kind)") }
        return [kind, detail, progressText].compactMap { $0 }.joined(separator: " · ")
    }
}

extension ProjectSession {
    /// The run in progress (a pipeline first: its steps start the other runs).
    var activity: RunActivity? {
        if let p = pipelineRun, p.isActive {
            let step = p.steps.first { $0.status == .running }
            return RunActivity(kind: p.name, detail: step?.title, done: p.steps.filter { [.passed, .failed, .skipped].contains($0.status) }.count, total: p.steps.count)
        }
        if let r = runs.last(where: \.isActive) {
            if case .queued = r.status { return RunActivity(kind: tr("Tests"), detail: r.title, isWaiting: true) }
            return RunActivity(kind: tr("Tests"), detail: r.title, done: r.reportedCount, total: r.expectedCount)
        }
        if let c = cypressRun, c.isActive {
            return RunActivity(kind: "Cypress", detail: c.progress?.spec ?? c.title, done: c.progress.map { $0.index - 1 },
                               total: c.progress?.total, isWaiting: c.phase == .queued)
        }
        if let p = playwrightRun, p.isActive {
            return RunActivity(kind: "Playwright", detail: p.current ?? p.title, done: p.finished, total: p.total,
                               isWaiting: p.phase == .queued)
        }
        if let j = jsUnitRun, j.isActive {
            return RunActivity(kind: j.framework.displayName, detail: j.title, done: j.finishedFiles.count, total: j.fileCount,
                               isWaiting: j.phase == .queued)
        }
        if let s = phpstanRun, s.isActive { return RunActivity(kind: "PHPStan", detail: "analysing") }
        if let p = pintRun, p.isActive { return RunActivity(kind: "Pint", detail: tr("checking code style")) }
        return nil
    }
}
