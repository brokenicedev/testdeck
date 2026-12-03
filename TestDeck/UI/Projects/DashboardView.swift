import Charts
import DeckDesign
import SwiftUI
import TestDeckKit

/// Project dashboard (top of the Overview): KPIs and charts from the history, the latest
/// known results and the discovered tests. The last *full* run is kept apart from partial runs.
struct DashboardView: View {
    let project: Project
    let session: ProjectSession
    let onShowTests: () -> Void
    @Environment(AppState.self) private var appState
    @State private var runs: [RunRecord] = []
    @State private var mostFailing: [FailingTest] = []
    @State private var regressions: Int?
    @State private var editingGate = false

    private var dashboard: ProjectDashboard {
        ProjectDashboard.build(catalog: session.catalog, board: session.board, runs: runs, mostFailing: mostFailing,
                               coverage: session.coverageSummaries.first?.lineRate, coverageThreshold: project.coverageThreshold,
                               regressions: regressions,
                               e2eTests: (session.cypress?.specs.flatMap { $0.tests.map(\.discovered) } ?? [])
                                   + (session.playwright?.specs.flatMap { $0.tests.map { $0.discovered(style: .playwright) } } ?? []),
                               e2eStatus: { session.status(of: $0) },
                               jsTests: session.jsUnit?.specs.flatMap { $0.tests.map { $0.discovered(style: .jsUnit) } } ?? [],
                               jsRunner: session.jsUnit?.framework.displayName ?? "Vitest",
                               jsStatus: { session.status(of: $0) })
    }

    var body: some View {
        let d = dashboard
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            kpis(d)
            QualityGateCard(gate: session.qualityGate(lastFullRun: runs.first(where: \.isFullRun)), pipeline: session.pipelineRun,
                            onPreCommit: session.isRunning || session.defaultProfile == nil ? nil : {
                                do { try session.runPreCommitCheck() } catch { appState.show(.error, error.localizedDescription) }
                            }) { editingGate = true }
            if runs.isEmpty {
                if session.catalog?.runner != nil { firstRunCard }
            } else {
                // Same-height charts in one row, then the lists at full width (whole test names).
                // Charts share the full width equally; two per row only when the window is narrow.
                let charts = chartCount(d)
                ViewThatFits(in: .horizontal) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 260), spacing: DeckMetrics.spacingL, alignment: .top), count: charts),
                              alignment: .leading, spacing: DeckMetrics.spacingL) { chartCards(d) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DeckMetrics.spacingL, alignment: .top), count: min(charts, 2)),
                              alignment: .leading, spacing: DeckMetrics.spacingL) { chartCards(d) }
                }
                if !d.slowest.isEmpty { slowestChart(d) }
                if !d.mostFailing.isEmpty { failingList(d) }
            }
        }
        .task(id: "\(session.projectID)-\(session.currentRun?.finishedAt?.timeIntervalSince1970 ?? 0)") { await load() }
        .sheet(isPresented: $editingGate) {
            QualityGateRulesSheet(project: project, session: session) { rules, threshold in
                editingGate = false
                appState.setGateRules(project, rules)
                if threshold != project.coverageThreshold { appState.setCoverageThreshold(project, threshold) }
            } onCancel: { editingGate = false }
        }
    }

    @ViewBuilder
    private func chartCards(_ d: ProjectDashboard) -> some View {
        resultsChart(d)
        distributionChart(d)
        durationChart(d)
        if suites(d).count > 1 { suitesChart(d) }
        if session.coverageSummaries.count > 1 { coverageChart }
    }

    private func chartCount(_ d: ProjectDashboard) -> Int {
        3 + (suites(d).count > 1 ? 1 : 0) + (session.coverageSummaries.count > 1 ? 1 : 0)
    }

    // MARK: KPIs

    private func kpis(_ d: ProjectDashboard) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: DeckMetrics.spacingM)], spacing: DeckMetrics.spacingM) {
            StatTile(systemImage: "testtube.2", tint: DeckStyle.accent, value: "\(d.discoveredTests)", label: "Tests",
                     caption: testsCaption(d))
                .help(d.perFramework.map { "\($0.name): \($0.count) tests" }.joined(separator: "\n"))
            StatTile(systemImage: "checkmark.circle.fill", tint: .green, value: "\(d.passed)", label: "Passed",
                     caption: d.successRate.map { "Success rate \(percent($0))" } ?? "No results yet")
            StatTile(systemImage: "xmark.circle.fill", tint: d.failed > 0 ? .red : .secondary, value: "\(d.failed)", label: "Failing",
                     caption: d.regressions.map { $0 > 0 ? "\($0) regression\($0 == 1 ? "" : "s") in the last full run" : "No regressions" } ?? "Latest result per test")
            StatTile(systemImage: "circle.dashed", tint: .secondary, value: "\(d.notRun)", label: "Not run",
                     caption: d.skipped > 0 ? "\(d.skipped) skipped or incomplete" : "Never executed")
            StatTile(systemImage: "chart.bar.doc.horizontal", tint: coverageTint(d), value: d.coverage.map { percent($0) } ?? "—",
                     label: "Coverage",
                     caption: d.coverageThreshold.map { "Minimum \(percent($0))" } ?? (d.coverage == nil ? "Not measured yet" : "No minimum set"))
            StatTile(systemImage: "flag.checkered", tint: fullRunTint(d), value: d.lastFullRun.flatMap(\.durationMs).map(seconds) ?? "—",
                     label: "Last full run",
                     caption: d.lastFullRun.map { $0.startedAt.formatted(.relative(presentation: .named)) + ($0.failures > 0 ? " · \($0.failures) failed" : "") } ?? "Run all tests once")
            StatTile(systemImage: "clock.arrow.circlepath", tint: .purple, value: "\(d.runCount)", label: "Runs",
                     caption: d.averageFullRunMs.map { "Avg full \(seconds($0))" } ?? (d.lastRun.map { "Last \($0.startedAt.formatted(.relative(presentation: .named)))" } ?? "None yet"))
            environmentTile
        }
    }

    private var environmentTile: some View {
        let profile = session.defaultProfile
        let validation = profile?.id.flatMap { session.validations[$0] }
        let ok = validation.map { !$0.hasErrors }
        return Button {
            if let profile { Task { await session.validate(profile) } }
        } label: {
            StatTile(systemImage: ok == false ? "exclamationmark.triangle.fill" : "server.rack",
                     tint: ok == nil ? .secondary : (ok! ? .green : .orange),
                     value: ok == nil ? "—" : (ok! ? "Ready" : "Problems"), label: profile?.name ?? "No environment",
                     caption: validation.map { "PHP \($0.phpVersion ?? "?")\($0.coverageDrivers.isEmpty ? "" : " · " + $0.coverageDrivers.joined(separator: ", "))" }
                        ?? "Click to validate")
        }
        .buttonStyle(.plain)
        .disabled(profile == nil)
        .help("Validate the default environment")
    }

    private var firstRunCard: some View {
        HStack(spacing: DeckMetrics.spacingL) {
            Image(systemName: "chart.xyaxis.line").font(.system(size: 30)).foregroundStyle(DeckStyle.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Run the tests to fill the dashboard").font(.headline)
                Text("Results, durations, failures and coverage of every run are collected here over time.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task {
                    do { try await session.run(.all) } catch { appState.show(.error, error.localizedDescription) }
                }
            } label: {
                Label("Run All", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(session.isRunning || session.defaultProfile == nil || session.catalog?.runner == nil)
        }
        .padding(DeckMetrics.spacingL)
        .deckCard()
    }

    // MARK: Charts

    private func chartCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        SectionCard(title) {
            content()
                .padding(DeckMetrics.spacingM)
                .frame(height: 190)
        }
    }

    private func resultsChart(_ d: ProjectDashboard) -> some View {
        chartCard("Results per run") {
            Chart {
                ForEach(Array(d.timeline.enumerated()), id: \.element.id) { i, p in
                    BarMark(x: .value("Run", i + 1), y: .value("Tests", p.passed))
                        .foregroundStyle(by: .value("Result", "Passed"))
                        .opacity(p.isFullRun ? 1 : 0.45)
                    BarMark(x: .value("Run", i + 1), y: .value("Tests", p.failed))
                        .foregroundStyle(by: .value("Result", "Failed"))
                        .opacity(p.isFullRun ? 1 : 0.45)
                    BarMark(x: .value("Run", i + 1), y: .value("Tests", p.skipped))
                        .foregroundStyle(by: .value("Result", "Skipped"))
                        .opacity(p.isFullRun ? 1 : 0.45)
                }
            }
            .chartForegroundStyleScale(["Passed": Color.green, "Failed": Color.red, "Skipped": Color.gray])
            .chartXAxis(.hidden)
            .chartLegend(position: .top, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                Text("Faded bars: partial runs").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func distributionChart(_ d: ProjectDashboard) -> some View {
        let slices: [(String, Int, Color)] = [("Passed", d.passed, .green), ("Failing", d.failed, .red),
                                              ("Skipped", d.skipped, .gray), ("Not run", d.notRun, Color.secondary.opacity(0.35))]
        return chartCard("Current status of all tests") {
            HStack(spacing: DeckMetrics.spacingL) {
                Chart(slices.filter { $0.1 > 0 }, id: \.0) { slice in
                    SectorMark(angle: .value("Tests", slice.1), innerRadius: .ratio(0.62), angularInset: 1.5)
                        .foregroundStyle(slice.2)
                }
                .frame(width: 160)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(slices, id: \.0) { slice in
                        HStack(spacing: 6) {
                            Circle().fill(slice.2).frame(width: 9, height: 9)
                            Text(slice.0)
                            Spacer()
                            Text("\(slice.1)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    private func durationChart(_ d: ProjectDashboard) -> some View {
        chartCard("Run duration") {
            Chart {
                ForEach(Array(d.timeline.enumerated()), id: \.element.id) { i, p in
                    if let ms = p.durationMs {
                        PointMark(x: .value("Run", i + 1), y: .value("Seconds", ms / 1000))
                            .foregroundStyle(p.isFullRun ? DeckStyle.accent : Color.secondary)
                            .symbolSize(p.isFullRun ? 40 : 18)
                        if p.isFullRun {
                            LineMark(x: .value("Run", i + 1), y: .value("Seconds", ms / 1000), series: .value("Kind", "Full runs"))
                                .foregroundStyle(DeckStyle.accent)
                        }
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let s = v.as(Double.self) { Text("\(Int(s))s") } } } }
        }
    }

    private var coverageChart: some View {
        let points = session.coverageSummaries.reversed().compactMap { s in s.lineRate.map { (s.createdAt, $0 * 100) } }
        return chartCard("Coverage") {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("Date", p.0), y: .value("Coverage", p.1)).interpolationMethod(.monotone)
                    PointMark(x: .value("Date", p.0), y: .value("Coverage", p.1)).symbolSize(16)
                }
                if let t = project.coverageThreshold {
                    RuleMark(y: .value("Minimum", t * 100)).foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartYScale(domain: 0...100)
        }
    }

    private func slowestChart(_ d: ProjectDashboard) -> some View {
        let rows = Array(d.slowest.prefix(10))
        let longest = rows.first?.durationMs ?? 1
        return SectionCard("Slowest tests") {
            // Two columns of five on a wide window, one column otherwise.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 520), spacing: DeckMetrics.spacingL, alignment: .top)],
                      alignment: .leading, spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, o in
                    SlowTestRow(rank: i + 1, outcome: o, share: (o.durationMs ?? 0) / longest, duration: seconds(o.durationMs ?? 0))
                }
            }
            .padding(.horizontal, DeckMetrics.spacingS)
            .padding(.vertical, DeckMetrics.spacingXS)
        }
    }

    private func failingList(_ d: ProjectDashboard) -> some View {
        SectionCard("Most frequent failures") {
            ForEach(d.mostFailing) { f in
                HStack {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name).lineLimit(1)
                        Text("Last failed \(f.lastFailedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(f.failures)/\(f.runs) runs").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    CountPill(Int((f.failureRate * 100).rounded()), "% of runs", systemImage: "percent", color: f.failureRate > 0.5 ? .red : .orange)
                }
                .detailRow()
            }
        }
    }

    /// PHP suites plus the Cypress specs, as in the Tests page.
    private func suites(_ d: ProjectDashboard) -> [(name: String, count: Int, isE2E: Bool)] {
        d.perSuite.map { ($0.name, $0.count, false) }
            + (session.jsUnit.map { [("JS · \($0.framework.displayName)", $0.testCount, false)] } ?? [])
            + (session.cypress.map { [("E2E · Cypress", $0.testCount, true)] } ?? [])
            + (session.playwright.map { [("E2E · Playwright", $0.testCount, true)] } ?? [])
    }

    private func suitesChart(_ d: ProjectDashboard) -> some View {
        let rows = suites(d)
        let top = max(1, rows.map(\.count).max() ?? 1)
        return chartCard("Tests per suite") {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows, id: \.name) { s in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(s.name).font(.caption).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text("\(s.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            // Thin bar, proportional to the largest suite.
                            GeometryReader { geo in
                                Capsule().fill(Color.secondary.opacity(0.12))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill((s.isE2E ? Color.teal : DeckStyle.accent).gradient)
                                            .frame(width: max(6, geo.size.width * CGFloat(s.count) / CGFloat(top)))
                                    }
                            }
                            .frame(height: 6)
                        }
                        .help(s.isE2E ? "\(s.count) Cypress tests" : "\(s.count) tests in the \(s.name) suite")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Data

    private func load() async {
        guard let store = session.historyStore else { return }
        runs = (try? store.runs(projectId: session.projectID, filter: HistoryFilter())) ?? []
        mostFailing = (try? store.mostFailing(projectId: session.projectID)) ?? []
        if let full = runs.first(where: \.isFullRun) {
            regressions = (try? store.regressions(runId: full.id))?.count
        } else {
            regressions = nil
        }
    }

    /// "479 PHP · 100 E2E" (the tile is narrow; the frameworks are in the tooltip); files and
    /// framework when there is only one kind.
    private func testsCaption(_ d: ProjectDashboard) -> String {
        guard session.catalog != nil || session.cypress != nil else { return "Discovering…" }
        let e2e = d.perFramework.first { $0.name == "E2E" }?.count ?? 0
        let js = session.jsUnit?.testCount ?? 0
        let php = d.discoveredTests - e2e - js
        if [php, js, e2e].filter({ $0 > 0 }).count > 1 {
            return [php > 0 ? "\(php) PHP" : nil, js > 0 ? "\(js) JS" : nil, e2e > 0 ? "\(e2e) E2E" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        }
        if d.perFramework.count > 1 {
            return d.perFramework.map { "\($0.count) \($0.name)" }.joined(separator: " · ")
        }
        let files = (session.catalog?.fileCount ?? 0) + (session.cypress?.specs.count ?? 0) + (session.jsUnit?.specs.count ?? 0) + (session.playwright?.specs.count ?? 0)
        return "\(files) files" + (d.perFramework.first.map { " · \($0.name)" } ?? "")
    }

    private func coverageTint(_ d: ProjectDashboard) -> Color {
        guard let c = d.coverage else { return .secondary }
        if let t = d.coverageThreshold { return c >= t ? .green : .red }
        return .blue
    }

    private func fullRunTint(_ d: ProjectDashboard) -> Color {
        guard let r = d.lastFullRun else { return .secondary }
        return r.failures > 0 ? .red : .green
    }

    private func seconds(_ ms: Double) -> String {
        ms >= 60_000 ? String(format: "%dm %02ds", Int(ms / 60_000), Int(ms / 1000) % 60)
            : ms >= 1000 ? String(format: "%.1fs", ms / 1000) : String(format: "%.0f ms", ms)
    }
}

/// One row of "Slowest tests": rank, test name with its class, duration; the row's background
/// fills in proportion to the slowest test.
private struct SlowTestRow: View {
    let rank: Int
    let outcome: TestOutcome
    let share: Double
    let duration: String

    private var severity: Color {
        let ms = outcome.durationMs ?? 0
        return ms >= 10_000 ? .red : ms >= 3_000 ? .orange : .secondary
    }

    private var context: String {
        if let cls = outcome.className?.split(separator: "\\").last { return String(cls) }
        return outcome.file.map { ($0 as NSString).lastPathComponent } ?? ""
    }

    var body: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            Text("\(rank)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(rank <= 3 ? severity : .secondary)
                .frame(width: 20, height: 20)
                .background((rank <= 3 ? severity : Color.secondary).opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(outcome.dataset.map { "\(outcome.name) · \($0)" } ?? outcome.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(context)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: DeckMetrics.spacingS)
            Text(duration)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(severity == .secondary ? Color.primary : severity)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(severity.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(alignment: .leading) {
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(DeckStyle.accent.opacity(0.10))
                    .frame(width: max(8, geo.size.width * CGFloat(min(share, 1))))
            }
        }
        .help("\(outcome.name)\n\(outcome.className ?? outcome.file ?? "")\n\(duration)")
    }
}
