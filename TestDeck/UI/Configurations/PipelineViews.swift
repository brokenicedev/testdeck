import DeckDesign
import SwiftUI
import TestDeckKit

extension PipelineRunState.StepStatus {
    var symbol: String {
        switch self {
        case .pending: "circle"
        case .running: "circle.dotted"
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "minus.circle"
        case .needsConfirmation: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .pending, .skipped: .secondary
        case .running: DeckStyle.accent
        case .passed: .green
        case .failed: .red
        case .needsConfirmation: .orange
        }
    }
}

/// The pipeline running or just finished: every step with its result, then the gate.
struct PipelineRunCard: View {
    let state: PipelineRunState
    let session: ProjectSession
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DeckMetrics.spacingS) {
                headerIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.name).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !state.log.isEmpty {
                    Button(showLog ? tr("Hide Output") : tr("Show Output")) { showLog.toggle() }
                        .buttonStyle(.deckOutline(compact: true))
                }
                if state.isActive {
                    Button {
                        Task { await session.stopPipeline() }
                    } label: {
                        Label(tr("Stop"), systemImage: "stop.fill")
                    }
                    .buttonStyle(.deckOutline(accent: .red, compact: true))
                } else {
                    Button {
                        session.pipelineRun = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help(tr("Hide"))
                }
            }
            .padding(DeckMetrics.spacingL)
            Divider()
            ForEach(state.steps) { step in
                HStack(spacing: DeckMetrics.spacingS) {
                    if step.status == .running {
                        ProgressView().controlSize(.small).frame(width: 20)
                    } else {
                        Image(systemName: step.status.symbol).foregroundStyle(step.status.color).frame(width: 20)
                    }
                    Text(step.title)
                    if let detail = step.detail {
                        Text(detail).font(.caption).foregroundStyle(step.status == .failed ? .red : .secondary).lineLimit(2)
                    }
                    Spacer()
                    if let d = step.duration {
                        Text(d.formatted(.units(allowed: [.minutes, .seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(Localization.locale)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .detailRow()
            }
            if state.applyGate {
                VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
                    HStack(spacing: DeckMetrics.spacingS) {
                        Image(systemName: state.gate?.status.symbol ?? "seal")
                            .foregroundStyle(state.gate?.status.color ?? .secondary)
                            .frame(width: 20)
                        Text(tr("Quality Gate"))
                        if let gate = state.gate {
                            Text(gate.status.title).font(.caption.weight(.semibold)).foregroundStyle(gate.status.color)
                        } else {
                            Text(state.isActive ? tr("At the end") : tr("Not evaluated")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    if let gate = state.gate, !gate.checks.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(gate.checks) { GateCheckChip(check: $0) }
                        }
                        .padding(.leading, 28)
                    }
                }
                .detailRow()
            }
            if showLog {
                ScrollView {
                    Text(state.log)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DeckMetrics.spacingM)
                }
                .frame(maxHeight: 220)
                .background(Color.primary.opacity(0.04))
            }
        }
        .deckCard()
    }

    @ViewBuilder
    private var headerIcon: some View {
        switch state.phase {
        case .running: ProgressView().controlSize(.small)
        case .finished(let passed):
            Image(systemName: passed ? "checkmark.seal.fill" : "xmark.seal.fill").font(.title3).foregroundStyle(passed ? .green : .red)
        case .stopped: Image(systemName: "stop.circle").font(.title3).foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        switch state.phase {
        case .running:
            let i = (state.steps.firstIndex { $0.status == .running } ?? 0) + 1
            return tr("Step {1} of {2}…", "\(i)", "\(state.steps.count)")
        case .finished(let passed):
            return (passed ? tr("Ready") : tr("Not ready")) + " · " + state.startedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Localization.locale))
        case .stopped:
            return tr("Stopped")
        }
    }
}
