import DeckDesign
import SwiftUI
import TestDeckKit

extension GateResult.Status {
    var title: String {
        switch self {
        case .passed: tr("Passed")
        case .failed: tr("Failed")
        case .incomplete: tr("Incomplete")
        }
    }

    var symbol: String {
        switch self {
        case .passed: "checkmark.seal.fill"
        case .failed: "xmark.seal.fill"
        case .incomplete: "seal"
        }
    }

    var color: Color {
        switch self {
        case .passed: .green
        case .failed: .red
        case .incomplete: .secondary
        }
    }
}

extension GateCheck.Status {
    var symbol: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .missing: "circle.dashed"
        }
    }

    var color: Color {
        switch self {
        case .passed: .green
        case .failed: .red
        case .missing: .secondary
        }
    }
}

/// The gate at the top of the dashboard: overall result and one chip per check.
struct QualityGateCard: View {
    let gate: GateResult
    var pipeline: PipelineRunState?
    var onPreCommit: (() -> Void)?
    let onEditRules: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingS) {
                Image(systemName: gate.status.symbol)
                    .font(.title2)
                    .foregroundStyle(gate.status.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("Quality Gate")).font(.caption).foregroundStyle(.secondary)
                    Text(gate.status.title).font(.headline).foregroundStyle(gate.status.color)
                }
            }
            .frame(minWidth: 130, alignment: .leading)
            .help(gate.status == .incomplete ? tr("Nothing failed, but some checks have no data yet") : "")

            Divider().frame(height: 32)

            if gate.checks.isEmpty {
                Text(tr("No rules enabled")).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(gate.checks) { GateCheckChip(check: $0) }
                }
            }
            Spacer(minLength: 0)
            if let pipeline, pipeline.isActive {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(tr("{1}: step {2} of {3}", "\(pipeline.name)", "\((pipeline.steps.firstIndex { $0.status == .running } ?? 0) + 1)", "\(pipeline.steps.count)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let onPreCommit {
                Button(action: onPreCommit) {
                    Label(tr("Pre-commit Check"), systemImage: "play.fill")
                }
                .buttonStyle(.deckOutline(accent: .green, compact: true))
                .help(tr("Pint, PHPStan and all the tests in a row, then the Quality Gate (Configurations page)"))
            }
            Button(tr("Rules…"), action: onEditRules)
                .buttonStyle(.deckOutline(compact: true))
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.vertical, DeckMetrics.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deckCard()
    }
}

struct GateCheckChip: View {
    let check: GateCheck

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: check.status.symbol).foregroundStyle(check.status.color)
            Text(check.title)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(check.status.color.opacity(check.status == .missing ? 0.08 : 0.12), in: Capsule())
        .help(check.detail)
    }
}

/// The gate a run was saved with (History).
struct GateBadge: View {
    let gate: GateResult

    var body: some View {
        Label(tr("Gate"), systemImage: gate.status.symbol)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(gate.status.color)
            .help(tr("Quality Gate {1}", "\(gate.status.title.lowercased())") + (gate.failedChecks.isEmpty ? "" : ": " + gate.failedChecks.map(\.title).joined(separator: ", ")))
    }
}

/// Every check of a saved gate, with its detail.
struct GateChecksList: View {
    let gate: GateResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(gate.checks) { check in
                HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingS) {
                    Image(systemName: check.status.symbol).foregroundStyle(check.status.color)
                    Text(check.title).fontWeight(.medium)
                    Text(check.detail).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .font(.callout)
            }
        }
    }
}

/// Which rules the gate applies. The minimum coverage is the project's coverage threshold.
struct QualityGateRulesSheet: View {
    let project: Project
    let session: ProjectSession
    let onSave: (QualityGateRules, Double?) -> Void
    let onCancel: () -> Void

    @State private var rules: QualityGateRules
    @State private var threshold: Double?
    @State private var limitMinutes: Double?

    init(project: Project, session: ProjectSession, onSave: @escaping (QualityGateRules, Double?) -> Void, onCancel: @escaping () -> Void) {
        self.project = project
        self.session = session
        self.onSave = onSave
        self.onCancel = onCancel
        let rules = project.gateRules ?? .defaults
        _rules = State(initialValue: rules)
        _threshold = State(initialValue: project.coverageThreshold.map { ($0 * 1000).rounded() / 10 })
        _limitMinutes = State(initialValue: rules.maxDurationSeconds.map { $0 / 60 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Quality Gate")).font(.title2.weight(.bold))
                Text(tr("The gate is green when every rule below passes. Rules for tools the project does not have are skipped."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                Section(tr("Tests")) {
                    Toggle(tr("No failing tests in the last full run"), isOn: $rules.noFailingTests)
                    HStack {
                        Toggle(tr("Full run takes at most"), isOn: Binding(get: { limitMinutes != nil },
                                                                     set: { limitMinutes = $0 ? (limitMinutes ?? 5) : nil }))
                        TextField("", value: Binding(get: { limitMinutes ?? 5 }, set: { limitMinutes = max($0, 0.1) }),
                                  format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 60)
                            .disabled(limitMinutes == nil)
                        Text("minutes").foregroundStyle(.secondary)
                    }
                    if let js = session.jsUnit {
                        Toggle(tr("No failing JS tests (latest {1} results)", "\(js.framework.displayName)"), isOn: $rules.noFailingJSTests)
                    }
                    if session.cypress != nil || session.playwright != nil {
                        Toggle(tr("No failing E2E tests (latest {1} results)", "\([session.cypress == nil ? nil : "Cypress", session.playwright == nil ? nil : "Playwright"].compactMap { $0 }.joined(separator: tr(" and ")))"), isOn: $rules.noFailingE2E)
                    }
                }
                Section(tr("Coverage")) {
                    HStack {
                        Toggle(tr("Line coverage at least"), isOn: Binding(get: { rules.minimumCoverage && threshold != nil },
                                                                     set: { on in
                                                                         rules.minimumCoverage = on
                                                                         if on, threshold == nil { threshold = 80 }
                                                                     }))
                        TextField("", value: Binding(get: { threshold ?? 80 }, set: { threshold = min(max($0, 0), 100) }),
                                  format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 60)
                            .disabled(!rules.minimumCoverage || threshold == nil)
                        Text("%").foregroundStyle(.secondary)
                    }
                    Toggle(tr("Coverage not lower than the previous full run"), isOn: $rules.coverageNotDropping)
                    Text(tr("Only full runs with coverage count: a partial run measures every untouched file at 0%. Same minimum as the Coverage page."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if session.hasPHPStan || session.hasPint {
                    Section(tr("Code quality")) {
                        if session.hasPHPStan {
                            Toggle(tr("No new PHPStan errors since the previous analysis"), isOn: $rules.noNewPHPStanErrors)
                        }
                        if session.hasPint {
                            Toggle(tr("Pint finds nothing to fix"), isOn: $rules.pintClean)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                Button(tr("Restore Defaults")) {
                    rules = .defaults
                    limitMinutes = nil
                }
                Spacer()
                Button(tr("Cancel"), role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(tr("Save")) {
                    var r = rules
                    r.maxDurationSeconds = limitMinutes.map { $0 * 60 }
                    let t = rules.minimumCoverage ? threshold.map { $0 / 100 } : project.coverageThreshold
                    onSave(r, t)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(DeckMetrics.spacingXL)
        .frame(width: 520)
    }
}
