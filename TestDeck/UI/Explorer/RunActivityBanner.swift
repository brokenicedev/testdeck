import DeckDesign
import SwiftUI
import TestDeckKit

/// Shows what a run started from another page is doing (Coverage, History, Configurations,
/// Overview): progress while it runs, the verdict afterwards, and why coverage is missing.
struct RunActivityBanner: View {
    let session: ProjectSession
    let onShowTests: () -> Void
    @State private var dismissedRunID: UUID?

    var body: some View {
        if let run = session.currentRun, run.id != dismissedRunID, run.isActive || recentlyFinished(run) {
            HStack(alignment: .center, spacing: DeckMetrics.spacingM) {
                if run.isActive {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(run.status == .running ? "Running" : run.status.title) · \(run.title)\(run.collectsCoverage ? " · with coverage" : "")")
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        ProgressView(value: Double(min(run.reportedCount, max(run.expectedCount, 1))), total: Double(max(run.expectedCount, 1)))
                            .tint(run.results.failures.isEmpty ? .green : .red)
                            .frame(maxWidth: 320)
                    }
                    Text("\(run.reportedCount) / \(run.expectedCount)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Label(run.status.title, systemImage: verdictSymbol(run))
                        .font(.callout.weight(.bold))
                        .foregroundStyle(verdictColor(run))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(run.title)\(run.collectsCoverage ? " · with coverage" : "")").font(.callout).lineLimit(1)
                        if let problem = run.coverageProblem {
                            Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        } else if run.collectsCoverage, run.coverage != nil {
                            Text(tr("Coverage report saved.")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                let r = run.results
                HStack(spacing: 6) {
                    CountPill(r.count(.passed), "passed", systemImage: "checkmark", color: .green)
                    let failed = r.count(.failed) + r.count(.error)
                    if failed > 0 { CountPill(failed, "failed", systemImage: "xmark", color: .red) }
                }
                Spacer(minLength: 0)
                if run.isActive {
                    Button {
                        Task { await session.stop() }
                    } label: {
                        Label(tr("Stop"), systemImage: "stop.fill")
                    }
                    .buttonStyle(.deckOutline(accent: .red, compact: true))
                }
                Button(tr("Show in Tests"), action: onShowTests)
                    .buttonStyle(.deckOutline(compact: true))
                if !run.isActive {
                    Button { dismissedRunID = run.id } label: { Image(systemName: "xmark") }
                        .buttonStyle(.deckIcon())
                        .help(tr("Dismiss"))
                }
            }
            .padding(.horizontal, DeckMetrics.spacingL)
            .padding(.vertical, DeckMetrics.spacingM)
            .deckCard(tint: run.isActive ? DeckStyle.accent : verdictColor(run))
            .transition(.opacity)
        }
    }

    private func recentlyFinished(_ run: TestRunState) -> Bool {
        guard let end = run.finishedAt else { return false }
        return Date().timeIntervalSince(end) < 600
    }

    private func verdictSymbol(_ run: TestRunState) -> String {
        switch run.status {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "stop.circle.fill"
        default: "exclamationmark.triangle.fill"
        }
    }

    private func verdictColor(_ run: TestRunState) -> Color {
        switch run.status {
        case .passed: .green
        case .failed: .red
        case .cancelled: .gray
        default: .orange
        }
    }
}
