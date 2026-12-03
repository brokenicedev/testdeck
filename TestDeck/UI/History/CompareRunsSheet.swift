import DeckDesign
import SwiftUI
import TestDeckKit

extension ProjectSession {
    /// A PHPUnit / Pest run of the History as it is exported.
    func report(for run: RunRecord) -> RunReport {
        RunReport(project: projectName, run: run, outcomes: (try? historyStore?.outcomes(runId: run.id)) ?? [],
                  framework: catalog?.runner?.displayName ?? "PHPUnit",
                  lineCoverage: coverageSummaries.first { $0.runId == run.id }?.lineRate)
    }

    /// A Cypress / Playwright / Vitest / Jest run as it is exported (nil while it is not saved yet).
    func report(forE2ERun id: UUID) -> RunReport? {
        guard let run = try? e2eStore?.run(id: id.uuidString) else { return nil }
        return RunReport(project: projectName, run: run,
                         lineCoverage: jsCoverageSummaries.first { $0.runId == run.id }?.lineRate)
    }
}

/// Two runs of the History side by side: new failures, fixes, added / removed and slower tests.
struct CompareRunsSheet: View {
    let session: ProjectSession
    let head: RunRecord
    /// Runs it can be compared with (the History minus `head`).
    let candidates: [RunRecord]
    @State private var baseID: String
    @State private var comparison: RunComparison?
    @Environment(\.dismiss) private var dismiss

    init(session: ProjectSession, head: RunRecord, candidates: [RunRecord]) {
        self.session = session
        self.head = head
        self.candidates = candidates
        // Default: the run just before this one.
        _baseID = State(initialValue: (candidates.first { $0.startedAt < head.startedAt } ?? candidates.first)?.id ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            HStack {
                Text("Compare Runs").font(.title2.weight(.bold))
                Spacer()
                Picker("Before", selection: $baseID) {
                    ForEach(candidates) { run in
                        Text(label(run)).tag(run.id)
                    }
                }
                .frame(maxWidth: 380)
            }
            if let c = comparison {
                ScrollView {
                    VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
                        summary(c)
                        section("New failures", c.newFailures, tone: .red)
                        section("Fixed", c.fixed, tone: .green)
                        section("Still failing", c.stillFailing, tone: .orange)
                        section("Added tests", c.added, tone: .blue)
                        section("Removed tests", c.removed, tone: .gray)
                        section("Slower", c.slower, tone: .orange, durations: true)
                        section("Faster", c.faster, tone: .green, durations: true)
                        if c.newFailures.isEmpty && c.fixed.isEmpty && c.stillFailing.isEmpty && c.added.isEmpty && c.removed.isEmpty {
                            NoticeBanner(tone: .info, message: "No test changed result between the two runs.")
                        }
                    }
                }
            } else {
                Spacer()
            }
            HStack {
                if let c = comparison {
                    ExportMenu(formats: ReportFormat.comparisonFormats) { ReportSource(c) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(DeckMetrics.spacingL)
        .frame(width: 760, height: 620)
        .task(id: baseID) { load() }
    }

    private func label(_ run: RunRecord) -> String {
        let date = run.startedAt.formatted(date: .abbreviated, time: .shortened)
        return "\(date) · \(run.scopeTitle) · \(run.statusTitle)"
    }

    private func load() {
        guard let base = candidates.first(where: { $0.id == baseID }) else { comparison = nil; return }
        // "Before" is always the older run, whichever was picked.
        let (older, newer) = base.startedAt <= head.startedAt ? (base, head) : (head, base)
        comparison = RunComparison(base: session.report(for: older), head: session.report(for: newer))
    }

    private func summary(_ c: RunComparison) -> some View {
        SectionCard("Before → After") {
            row("Run", c.base.startedAt.formatted(date: .abbreviated, time: .standard), c.head.startedAt.formatted(date: .abbreviated, time: .standard))
            row("Scope", c.base.title, c.head.title)
            row("Tests", "\(c.base.total)", "\(c.head.total)")
            row("Failed", "\(c.base.failed)", "\(c.head.failed)")
            row("Duration", seconds(c.base.durationMs), seconds(c.head.durationMs))
            if c.base.lineCoverage != nil || c.head.lineCoverage != nil {
                row("Line coverage", percent(c.base.lineCoverage), percent(c.head.lineCoverage))
            }
            if c.base.gitSha != nil || c.head.gitSha != nil {
                row("Commit", (c.base.gitBranch.map { $0 + " @ " } ?? "") + String((c.base.gitSha ?? "—").prefix(10)),
                    (c.head.gitBranch.map { $0 + " @ " } ?? "") + String((c.head.gitSha ?? "—").prefix(10)))
            }
        }
    }

    private func row(_ title: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(before).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Text(after).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
                .fontWeight(before == after ? .regular : .semibold)
        }
        .detailRow()
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [RunComparison.Change], tone: Color, durations: Bool = false) -> some View {
        if !list.isEmpty {
            SectionCard("\(title) (\(list.count))") {
                ForEach(list) { ch in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            RunStatusIcon(RunStatus(rawValue: (ch.after ?? ch.before)?.rawValue ?? "") ?? .notRun)
                            Text(ch.group.isEmpty ? ch.name : "\(ch.group) › \(ch.name)")
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(durations ? "\(seconds(ch.beforeMs)) → \(seconds(ch.afterMs))"
                                           : "\(word(ch.before)) → \(word(ch.after))")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(tone)
                        }
                        if let m = ch.message, ch.after?.isFailure == true {
                            Text(m).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .detailRow()
                }
            }
        }
    }

    private func word(_ s: TestStatus?) -> String { s.map { RunStatus(rawValue: $0.rawValue)?.label ?? $0.rawValue } ?? "—" }
    private func seconds(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        return ms < 1000 ? String(format: "%.0f ms", ms) : String(format: "%.2f s", ms / 1000)
    }
    private func percent(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0 * 100) } ?? "—" }
}
