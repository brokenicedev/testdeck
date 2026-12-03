import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Label / value row used by the overview cards.
struct InfoRow: View {
    let title: String
    let value: String
    var caption: String?
    var status: Bool?
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: DeckMetrics.spacingM)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 5) {
                    if let status {
                        Image(systemName: status ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(status ? .green : .red)
                            .accessibilityLabel(status ? "OK" : tr("Missing"))
                    }
                    Text(value)
                        .font(monospaced ? .body.monospaced() : .body)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .detailRow()
    }
}

/// Configuration problems with their fix. Commands are copied, never run.
struct ProblemsSection: View {
    let issues: [DiscoveryIssue]

    var body: some View {
        // Nothing at all when there are no problems: no "all good" banner.
        if !issues.isEmpty {
            DetailSection(tr("Problems"), footer: tr("TestDeck never runs these commands on its own: copy them into your terminal.")) {
                Text("\(issues.count)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.secondary.opacity(0.15), in: Capsule())
            } content: {
                ForEach(issues) { issue in
                    IssueRow(issue: issue)
                }
            }
        }
    }
}

private struct IssueRow: View {
    let issue: DiscoveryIssue

    var body: some View {
        HStack(alignment: .top, spacing: DeckMetrics.spacingM) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.system(size: 15))
                .frame(width: 18)
                .accessibilityLabel(label)
            VStack(alignment: .leading, spacing: DeckMetrics.spacingXS) {
                Text(issue.title).font(.body.weight(.semibold))
                Text(issue.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let suggestion = issue.suggestion {
                    Text(suggestion)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let command = issue.command {
                    CommandBox(command: command)
                        .padding(.top, 2)
                }
            }
            .textSelection(.enabled)
        }
        .detailRow()
    }

    private var icon: String {
        switch issue.severity {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private var color: Color {
        switch issue.severity {
        case .error: .red
        case .warning: .orange
        case .info: .blue
        }
    }

    private var label: String {
        switch issue.severity {
        case .error: tr("Error")
        case .warning: tr("Warning")
        case .info: tr("Information")
        }
    }
}

/// A command shown in monospace with a Copy button.
struct CommandBox: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? tr("Copied") : tr("Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.deckOutline(compact: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DeckStyle.current.codeBackground, in: RoundedRectangle(cornerRadius: DeckMetrics.chipRadius))
        .overlay {
            RoundedRectangle(cornerRadius: DeckMetrics.chipRadius).strokeBorder(DeckStyle.cardBorder)
        }
    }
}

/// Cards with what discovery found.
struct DiscoverySections: View {
    let report: DiscoveryReport
    /// Latest Pint check, shown under Pint in "Code quality".
    var pintCheck: QualityRun?
    /// Latest PHPStan analysis, shown under PHPStan / Larastan.
    var phpstanRun: QualityRun?

    var body: some View {
        stack
        testing
        if let config = report.phpunit, !config.suites.isEmpty { suites(config) }
        if let db = report.testDatabase { database(db) }
        if !report.qualityTools.isEmpty { quality }
        environment
        if !report.ci.isEmpty { ci }
    }

    // MARK: Cards

    private var stack: some View {
        DetailSection(tr("Stack")) {
            InfoRow(title: tr("Project"), value: projectType)
            if let php = report.php {
                InfoRow(title: tr("PHP required"), value: php.constraint ?? tr("Not declared"),
                        caption: php.platform.map { tr("Platform pinned to {1}", "\($0)") })
                InfoRow(title: tr("Composer packages"), value: php.vendorInstalled ? tr("Installed") : tr("Not installed"),
                        caption: php.hasLock ? nil : tr("No composer.lock"), status: php.vendorInstalled)
            }
            if let node = report.node {
                InfoRow(title: tr("Package manager"), value: node.packageManager.rawValue,
                        caption: node.lockFiles.isEmpty ? tr("No lock file") : node.lockFiles.joined(separator: ", "))
                if node.engine != nil || node.pinnedVersion != nil {
                    InfoRow(title: tr("Node.js"), value: node.pinnedVersion ?? node.engine ?? "",
                            caption: node.pinnedVersion != nil ? tr("From .nvmrc / .node-version") : "engines.node")
                }
                InfoRow(title: tr("Node packages"), value: node.modulesInstalled ? tr("Installed") : tr("Not installed"), status: node.modulesInstalled)
            }
        }
    }

    private var projectType: String {
        if report.isLaravel { return tr("Laravel {1}", "\(report.php?.laravelVersion ?? "")").trimmingCharacters(in: .whitespaces) }
        switch (report.php != nil, report.node != nil) {
        case (true, true): return tr("PHP + JavaScript")
        case (true, false): return "PHP"
        case (false, true): return tr("JavaScript")
        default: return tr("Unknown")
        }
    }

    private var testing: some View {
        DetailSection(tr("Test frameworks")) {
            if report.testingFrameworks.isEmpty {
                Text(tr("No test framework detected.")).foregroundStyle(.secondary).detailRow()
            }
            ForEach(report.testingFrameworks) { framework in
                frameworkRow(framework)
            }
        }
    }

    private var quality: some View {
        DetailSection(tr("Code quality")) {
            ForEach(report.qualityTools) { tool in
                frameworkRow(tool)
                if tool.kind == (report.framework(.larastan) != nil ? .larastan : .phpstan), let run = phpstanRun {
                    InfoRow(title: tr("Last analysis"), value: analysisResult(run),
                            caption: run.startedAt.formatted(.relative(presentation: .named).locale(Localization.locale)) + tr(" · Quality page"),
                            status: run.status == .clean ? true : (run.status == .failed ? false : nil))
                }
                if tool.kind == .pint, let check = pintCheck {
                    InfoRow(title: tr("Last style check"), value: styleResult(check),
                            caption: check.startedAt.formatted(.relative(presentation: .named).locale(Localization.locale)) + tr(" · Quality page"),
                            status: check.status == .clean ? true : (check.status == .failed ? false : nil))
                }
            }
        }
    }

    private func analysisResult(_ run: QualityRun) -> String {
        switch run.status {
        case .clean: return tr("No errors")
        case .issues:
            var text = run.issueCount == 1 ? tr("1 error") : tr("{1} errors", "\(run.issueCount)")
            if let new = run.analysis?.comparison?.newCount, new > 0 { text += tr(" (+{1} new)", "\(new)") }
            return text
        case .failed: return tr("Could not run")
        case .cancelled: return tr("Stopped")
        }
    }

    private func styleResult(_ run: QualityRun) -> String {
        switch run.status {
        case .clean: return tr("Code style OK")
        case .issues: return run.issueCount == 1 ? tr("1 file to fix") : tr("{1} files to fix", "\(run.issueCount)")
        case .failed: return tr("Could not run")
        case .cancelled: return tr("Stopped")
        }
    }

    private func frameworkRow(_ f: DetectedFramework) -> some View {
        let caption = ([f.package] + f.configFiles).joined(separator: " · ")
        let installed = f.installedVersion != nil && (f.binary == nil || f.binaryPresent)
        return InfoRow(title: f.kind.displayName,
                       value: f.installedVersion ?? (f.constraint.map { tr("{1} (not installed)", "\($0)") } ?? tr("Not installed")),
                       caption: caption, status: installed)
    }

    private func suites(_ config: PHPUnitConfig) -> some View {
        DetailSection(tr("Test suites"), footer: tr("From {1}{2}.", "\(config.file)", "\(config.schemaVersion.map { " (schema \($0))" } ?? "")")) {
            ForEach(config.suites, id: \.name) { suite in
                InfoRow(title: suite.name, value: (suite.directories + suite.files).joined(separator: "\n"), monospaced: true)
            }
        }
    }

    private func database(_ db: TestDatabase) -> some View {
        DetailSection(tr("Test database"), footer: tr("Resolved like Laravel: phpunit.xml, then .env.testing, then .env. Verified again before every run.")) {
            InfoRow(title: tr("Connection"), value: db.connection?.value ?? tr("Not set"), caption: db.connection?.source)
            InfoRow(title: tr("Database"), value: db.database?.value ?? tr("Not set"), caption: db.database?.source)
            if let host = db.host { InfoRow(title: tr("Host"), value: host.value, caption: host.source) }
            if let port = db.port { InfoRow(title: tr("Port"), value: port.value, caption: port.source) }
            if let dev = db.development.database {
                InfoRow(title: tr("Development database"), value: dev, caption: ".env\(db.development.host.map { " · \($0)" } ?? "")")
            }
        }
    }

    private var environment: some View {
        DetailSection(tr("Environment")) {
            InfoRow(title: tr("Env files"), value: report.environment.envFiles.isEmpty ? tr("None") : report.environment.envFiles.joined(separator: ", "))
            if !report.docker.composeFiles.isEmpty {
                InfoRow(title: "Docker Compose", value: report.docker.services.joined(separator: ", "),
                        caption: report.docker.composeFiles.joined(separator: ", "))
            }
            if report.docker.hasDockerfile {
                InfoRow(title: tr("Dockerfile"), value: tr("Present"))
            }
            if report.docker.sailDeclared {
                InfoRow(title: "Laravel Sail", value: report.docker.sailInstalled ? tr("Available") : tr("Declared, not installed"),
                        status: report.docker.sailInstalled)
            }
            InfoRow(title: tr("Coverage driver"), value: tr("Checked when validating an environment"),
                    caption: tr("Xdebug / PCOV depend on the PHP that runs the tests"))
        }
    }

    private var ci: some View {
        DetailSection(tr("CI/CD")) {
            ForEach(report.ci, id: \.self) { config in
                InfoRow(title: config.provider.rawValue, value: config.path, monospaced: true)
            }
        }
    }
}
