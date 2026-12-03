import AppKit
import Charts
import DeckDesign
import SwiftUI
import TestDeckKit

/// Code coverage of a project: totals vs threshold, trend, files (folders aggregated) and
/// the source of the selected file with covered / uncovered lines.
struct CoverageView: View {
    let project: Project
    let session: ProjectSession
    @Environment(AppState.self) private var appState

    @State private var selectedReportID: Int64?
    @State private var report: CoverageReport?
    @State private var previous: CoverageReport?
    @State private var selectedFile: String?
    @State private var search = ""
    @State private var sort: Sort = .lowest
    @State private var onlyUncovered = false
    @State private var editingThreshold = false
    /// "php" or "js": the two coverages are measured by different tools on different files.
    @AppStorage("coverage.language") private var language = "php"

    enum Sort: String, CaseIterable { case lowest = "Lowest coverage", path = "Path" }

    private var hasJS: Bool { session.jsUnit != nil || !session.jsCoverageSummaries.isEmpty }
    private var hasPHP: Bool { session.catalog?.runner != nil || !session.coverageSummaries.isEmpty }
    private var isJS: Bool { hasJS && (language == "js" || !hasPHP) }
    private var summaries: [CoverageSummary] { isJS ? session.jsCoverageSummaries : session.coverageSummaries }
    private var current: CoverageSummary? { summaries.first { $0.id == selectedReportID } ?? summaries.first }

    var body: some View {
        VStack(spacing: DeckMetrics.spacingM) {
            if hasJS && hasPHP {
                Picker("Language", selection: $language) {
                    Text("PHP").tag("php")
                    Text("JavaScript · \(session.jsUnit?.framework.displayName ?? "JS")").tag("js")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            pageContent
        }
        .onChange(of: language) { selectedReportID = nil; selectedFile = nil }
        .padding(.horizontal, DeckMetrics.pagePadding)
        .padding(.bottom, DeckMetrics.spacingL)
        // Reload when the vendor/ links are known too: they map packages' real paths.
        .task(id: "\(isJS)-\(current?.id ?? 0)-\(session.vendorLinks.count)") { load() }
        .sheet(isPresented: $editingThreshold) {
            ThresholdSheet(value: project.coverageThreshold) { appState.setCoverageThreshold(project, $0) }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        Group {
            if summaries.isEmpty {
                emptyState
            } else {
                VStack(spacing: DeckMetrics.spacingM) {
                    summaryRow
                    HStack(alignment: .top, spacing: DeckMetrics.spacingM) {
                        VStack(spacing: DeckMetrics.spacingM) {
                            if summaries.count > 1 { trend }
                            fileList
                        }
                        .frame(width: 440)
                        sourcePanel
                    }
                }
            }
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: DeckMetrics.spacingL) {
            ContentUnavailableView {
                Label("No coverage yet", systemImage: "chart.bar.doc.horizontal")
            } description: {
                Text(requirementsText)
            } actions: {
                if isJS, let js = session.jsUnit {
                    Button {
                        Task {
                            do { try await session.runJSUnit(files: nil, title: "All \(js.framework.displayName) tests", coverage: true) }
                            catch { appState.show(.error, error.localizedDescription) }
                        }
                    } label: {
                        Label("Run All \(js.framework.displayName) Tests with Coverage", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(session.jsUnitRun?.isActive == true || !session.hasJSUnitBinary)
                } else {
                    Button {
                        Task {
                            do { try await session.run(.all, coverage: true) }
                            catch { appState.show(.error, error.localizedDescription) }
                        }
                    } label: {
                        Label("Run All with Coverage", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(session.isRunning || session.defaultProfile == nil || session.catalog?.runner == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .deckCard()
    }

    private var requirementsText: String {
        if isJS {
            return session.jsUnit?.framework == .jest
                ? "Jest measures coverage with its built-in Istanbul: run the tests with Coverage on."
                : "Vitest needs a coverage provider: npm install -D @vitest/coverage-v8 (or @vitest/coverage-istanbul), then run the tests with Coverage on."
        }
        var parts = ["Coverage needs PCOV or Xdebug in the PHP that runs the tests"]
        if let id = session.defaultProfile?.id, let v = session.validations[id] {
            parts[0] += v.coverageDrivers.isEmpty ? " (none found in “\(session.defaultProfile!.name)”)"
                : " (“\(session.defaultProfile!.name)” has \(v.coverageDrivers.joined(separator: " and ")))"
        }
        if let sources = session.report?.phpunit?.sourceIncludes {
            parts.append(sources.isEmpty ? "and a <source><include> section in phpunit.xml (missing)" : "and measures \(sources.joined(separator: ", "))")
        }
        return parts.joined(separator: " ") + "."
    }

    // MARK: Summary

    private var summaryRow: some View {
        let s = current!
        let prevSummary = summaries.drop { $0.id != s.id }.dropFirst().first
        let delta = zip2(s.lineRate, prevSummary?.lineRate).map { $0 - $1 }
        let threshold = project.coverageThreshold
        return HStack(spacing: DeckMetrics.spacingM) {
            StatTile(systemImage: "text.line.first.and.arrowtriangle.forward", tint: tint(s.lineRate, threshold),
                     value: percent(s.lineRate), label: "Lines",
                     caption: "\(s.linesCovered) of \(s.linesTotal)\(delta.map { " · " + signed($0) } ?? "")")
            StatTile(systemImage: "function", tint: .blue, value: percent(s.methodRate), label: isJS ? "Functions" : "Methods",
                     caption: s.methodsTotal.map { "\(s.methodsCovered ?? 0) of \($0)" } ?? "Not in this report")
            StatTile(systemImage: "arrow.triangle.branch", tint: .purple, value: percent(s.branchRate), label: "Branches",
                     caption: s.branchesTotal == nil ? "Not available (needs path coverage)" : "\(s.branchesCovered ?? 0) of \(s.branchesTotal!)")
            Button { editingThreshold = true } label: {
                StatTile(systemImage: threshold == nil ? "flag" : (s.lineRate ?? 0) >= threshold! ? "checkmark.seal.fill" : "xmark.seal.fill",
                         tint: threshold == nil ? .secondary : ((s.lineRate ?? 0) >= threshold! ? .green : .red),
                         value: threshold.map { percent($0) } ?? "—", label: "Minimum",
                         caption: threshold == nil ? "Click to set a threshold" : ((s.lineRate ?? 0) >= threshold! ? "Met" : "Not met"))
            }
            .buttonStyle(.plain)
            .help("Minimum line coverage for this project")
            VStack(alignment: .trailing, spacing: 4) {
                Menu {
                    ForEach(summaries) { r in
                        Button("\(r.createdAt.formatted(date: .abbreviated, time: .shortened)) — \(percent(r.lineRate))") {
                            selectedReportID = r.id
                        }
                    }
                } label: {
                    Label(s.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                }
                .fixedSize()
                Text("\(driverName(s.driver)) · \(s.format.capitalized)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func driverName(_ driver: String?) -> String {
        switch driver {
        case "pcov": "PCOV"
        case "xdebug": "Xdebug"
        case let d?: JSUnitFramework(rawValue: d)?.displayName ?? d
        case nil: "Driver unknown"
        }
    }

    // MARK: Trend

    private var trend: some View {
        let points = summaries.reversed().compactMap { s in s.lineRate.map { (date: s.createdAt, rate: $0 * 100) } }
        return SectionCard("Line coverage over time") {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("Run", p.date), y: .value("Coverage", p.rate))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Run", p.date), y: .value("Coverage", p.rate))
                        .symbolSize(18)
                }
                if let t = project.coverageThreshold {
                    RuleMark(y: .value("Minimum", t * 100))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Int.self) { Text("\(v)%") }
                    }
                }
            }
            .frame(height: 110)
            .padding(DeckMetrics.spacingM)
        }
    }

    // MARK: Files

    private var files: [CoverageFile] {
        guard let report else { return [] }
        var list = report.files.filter { search.isEmpty || $0.path.matchesFilter(search) }
        if onlyUncovered { list = list.filter { $0.linesTotal > 0 && $0.linesCovered == 0 } }
        switch sort {
        case .lowest: list.sort { ($0.lineRate ?? 2, $0.path) < ($1.lineRate ?? 2, $1.path) }
        case .path: list.sort { $0.path < $1.path }
        }
        return list
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack(spacing: DeckMetrics.spacingS) {
                FilterField("Filter files", text: $search, maxWidth: .infinity)
                FilterMenu("Sort", systemImage: "arrow.up.arrow.down", selection: $sort,
                           options: Sort.allCases.map { ($0, $0.rawValue) }, defaultValue: .lowest)
                Toggle("0% only", isOn: $onlyUncovered)
                    .toggleStyle(.checkbox)
                    .help("Files with no covered line")
            }
            if let report, let previous {
                let drops = report.regressions(since: previous)
                if !drops.isEmpty {
                    NoticeBanner(tone: .warning, message: "Coverage dropped in \(drops.count) file\(drops.count == 1 ? "" : "s") since the previous report: \(drops.prefix(3).map { "\(($0.file.path as NSString).lastPathComponent) \(percent($0.before)) → \(percent($0.after))" }.joined(separator: ", "))")
                }
            }
            List(selection: $selectedFile) {
                ForEach(files) { f in
                    FileCoverageRow(file: f).tag(f.path)
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: DeckStyle.cardCornerRadius, style: .continuous))
            .deckCard()
            .overlay { if files.isEmpty { ContentUnavailableView.search } }
            if let report {
                Text("\(report.files.count) files · \(report.uncoveredFiles.count) with no coverage")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Source

    @ViewBuilder
    private var sourcePanel: some View {
        if let path = selectedFile, let file = report?.files.first(where: { $0.path == path }) {
            SourceCoverageView(project: project, file: file, isJS: isJS)
                .id(path)
        } else {
            ContentUnavailableView("Select a file", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Its source appears here with covered lines in green and uncovered lines in red."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .deckCard()
        }
    }

    // MARK: Data

    private func load() {
        guard let s = current else { report = nil; return }
        report = session.coverageReport(s)
        if let prev = summaries.drop(while: { $0.id != s.id }).dropFirst().first {
            previous = session.coverageReport(prev)
        } else {
            previous = nil
        }
        if selectedFile == nil || !(report?.files.contains { $0.path == selectedFile } ?? false) {
            selectedFile = files.first?.path
        }
    }

    private func tint(_ rate: Double?, _ threshold: Double?) -> Color {
        guard let rate else { return .secondary }
        if let threshold { return rate >= threshold ? .green : .red }
        return rate >= 0.8 ? .green : rate >= 0.5 ? .orange : .red
    }

    private func zip2(_ a: Double?, _ b: Double?) -> (Double, Double)? {
        guard let a, let b else { return nil }
        return (a, b)
    }
}

func percent(_ rate: Double?) -> String {
    guard let rate else { return "N/A" }
    return String(format: rate >= 0.995 || rate == 0 ? "%.0f%%" : "%.1f%%", rate * 100)
}

private func signed(_ delta: Double) -> String {
    let points = delta * 100
    if abs(points) < 0.05 { return "no change" }
    return String(format: "%@%.1f pts", points > 0 ? "+" : "−", abs(points))
}

private struct FileCoverageRow: View {
    let file: CoverageFile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text((file.path as NSString).lastPathComponent).lineLimit(1)
                Spacer()
                Text(percent(file.lineRate))
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(color)
            }
            CoverageBar(rate: file.lineRate, color: color)
            Text((file.path as NSString).deletingLastPathComponent)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.vertical, 3)
    }

    private var color: Color {
        guard let r = file.lineRate else { return .secondary }
        return r >= 0.8 ? .green : r >= 0.5 ? .orange : .red
    }
}

private struct CoverageBar: View {
    let rate: Double?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule().fill(color).frame(width: geo.size.width * CGFloat(rate ?? 0))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// Source with coverage highlighting.
private struct SourceCoverageView: View {
    let project: Project
    let file: CoverageFile
    var isJS = false
    @State private var lines: [String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Text("\(file.linesCovered) of \(file.linesTotal) lines · \(percent(file.lineRate))\(file.methodsTotal.map { " · \(isJS ? "functions" : "methods") \(file.methodsCovered ?? 0)/\($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { try? await ExternalApps.openFile(project.url.appendingPathComponent(file.path), line: file.uncoveredLines.first) }
                } label: {
                    Label("Open", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.deckOutline(compact: true))
                .help("Open at the first uncovered line")
            }
            .padding(DeckMetrics.spacingM)
            Divider()
            if let lines {
                let covered = Set(file.coveredLines), uncovered = Set(file.uncoveredLines)
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, text in
                            let n = i + 1
                            HStack(spacing: 8) {
                                Text("\(n)")
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                                Rectangle()
                                    .fill(covered.contains(n) ? Color.green : uncovered.contains(n) ? Color.red : .clear)
                                    .frame(width: 3)
                                Text(text.isEmpty ? " " : text)
                                    .textSelection(.enabled)
                                    .fixedSize()
                            }
                            .padding(.trailing, 12)
                            .background(covered.contains(n) ? Color.green.opacity(0.10) : uncovered.contains(n) ? Color.red.opacity(0.13) : .clear)
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.vertical, DeckMetrics.spacingS)
                }
            } else {
                Text("The file is not available on this Mac.").foregroundStyle(.secondary).padding()
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .deckCard()
        .task(id: file.path) {
            let url = project.url.appendingPathComponent(file.path)
            lines = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n")
        }
    }
}

private struct ThresholdSheet: View {
    let value: Double?
    let onSave: (Double?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = true
    @State private var percentValue = 80.0

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            Text("Minimum line coverage").font(.headline)
            Toggle("Require a minimum", isOn: $enabled)
            HStack {
                Slider(value: $percentValue, in: 0...100, step: 1)
                Text("\(Int(percentValue))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .disabled(!enabled)
            Text("Shown on the Coverage page and used by quality gates later.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(enabled ? percentValue / 100 : nil)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
        .onAppear {
            enabled = true   // opening the sheet is meant to set a minimum; untick to remove it
            percentValue = (value ?? 0.8) * 100
        }
    }
}
