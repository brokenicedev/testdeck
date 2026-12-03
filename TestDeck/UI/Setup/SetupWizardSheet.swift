import DeckDesign
import DeckProcess
import SwiftUI
import TestDeckKit

/// Configuration Wizard: choose → review (diffs and commands, nothing changed yet) → apply
/// (commands in the project's environment, files written with a backup) → diagnostic run.
struct SetupWizardSheet: View {
    let project: Project
    let session: ProjectSession
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum Phase { case choose, review, apply }
    enum ActionState: Equatable { case pending, running, done, failed(String), skipped }

    @State private var phase: Phase = .choose
    @State private var options = SetupOptions()
    @State private var plan: [SetupAction] = []
    @State private var states: [String: ActionState] = [:]
    @State private var log: [String] = []
    @State private var isApplying = false
    @State private var finished = false
    @State private var backupFolder: URL?
    @State private var ranCypressExample = false

    private var report: DiscoveryReport? { session.report }
    private var hasRunner: Bool { report?.framework(.pest) != nil || report?.framework(.phpunit) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Group {
                switch phase {
                case .choose: choose
                case .review: review
                case .apply: apply
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 760, height: 680)
        .onAppear {
            if let report { options = SetupPlanner.recommendations(for: report) }
        }
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(spacing: DeckMetrics.spacingM) {
            Image(systemName: "wand.and.stars").font(.title2).foregroundStyle(DeckStyle.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Configuration Wizard")).font(.title3.weight(.semibold))
                Text(tr("Nothing in {1} changes before you confirm the reviewed plan.", "\(project.name)"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                stepDot(tr("Choose"), .choose)
                stepDot(tr("Review"), .review)
                stepDot(tr("Apply"), .apply)
            }
        }
        .padding(20)
    }

    private func stepDot(_ title: String, _ p: Phase) -> some View {
        let active = phase == p
        return Text(title)
            .font(.caption.weight(active ? .semibold : .regular))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(active ? DeckStyle.accent.opacity(0.18) : Color.clear, in: Capsule())
            .foregroundStyle(active ? DeckStyle.accent : .secondary)
    }

    private var footer: some View {
        HStack {
            if let profile = session.defaultProfile {
                Label(tr("Commands run with {1}", "\(profile.name)"), systemImage: profile.kind.usesDocker ? "shippingbox" : "terminal")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch phase {
            case .choose:
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Review Changes")) {
                    if let report { plan = SetupPlanner.plan(for: report, root: project.url, options: options) }
                    phase = .review
                }
                .keyboardShortcut(.defaultAction)
                .disabled(report == nil)
            case .review:
                Button(tr("Back")) { phase = .choose }
                Button(tr("Apply {1} Changes", "\(plan.filter { if case .manual = $0.kind { false } else { true } }.count)")) {
                    phase = .apply
                    Task { await applyPlan() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(plan.isEmpty)
            case .apply:
                if let backupFolder {
                    Button(tr("Show Backups")) { NSWorkspace.shared.activateFileViewerSelecting([backupFolder]) }
                }
                Button(finished ? tr("Done") : tr("Close")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplying)
            }
        }
        .padding(16)
    }

    // MARK: Choose

    private var choose: some View {
        Form {
            if report?.php != nil {
                phpSections
            }
            cypressSection
            if report?.php != nil {
                Section(tr("Check")) {
                    Toggle(tr("Add a diagnostic test and run it at the end"), isOn: $options.diagnosticTest)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var phpSections: some View {
            Section(tr("Test framework")) {
                if hasRunner {
                    LabeledContent(tr("Installed"), value: [report?.framework(.pest).map { tr("Pest {1}", "\($0.installedVersion ?? "")") },
                                                        report?.framework(.phpunit).map { tr("PHPUnit {1}", "\($0.installedVersion ?? "")") }]
                        .compactMap { $0 }.joined(separator: " · "))
                } else {
                    // Non-optional tags (DESIGN_SYSTEM.md §5b).
                    Picker(tr("Install"), selection: Binding(get: { options.installFramework?.rawValue ?? "none" },
                                                         set: { options.installFramework = SetupOptions.Framework(rawValue: $0) })) {
                        Text(tr("Nothing")).tag("none")
                        Text(tr("Pest (recommended for Laravel)")).tag("pest")
                        Text("PHPUnit").tag("phpunit")
                    }
                    Text(tr("Composer chooses the version compatible with the project's PHP. Run the wizard again afterwards to configure the test database."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if report?.isLaravel == true, report?.phpunit != nil {
                Section {
                    if let db = report?.testDatabase {
                        LabeledContent(tr("Now"), value: [db.connection?.value, db.database?.value, db.host?.value].compactMap { $0 }.joined(separator: " · "))
                    }
                    Picker(tr("Use"), selection: $options.database) {
                        Text(tr("Keep as it is")).tag(SetupOptions.Database.keep)
                        Text(tr("SQLite in memory")).tag(SetupOptions.Database.sqliteMemory)
                        Text(tr("A dedicated database")).tag(SetupOptions.Database.dedicated)
                    }
                    if options.database == .dedicated {
                        TextField(tr("Database name"), text: $options.dedicatedName)
                    }
                } header: {
                    Text(tr("Test database"))
                } footer: {
                    Text(tr("Set in phpunit.xml, so it never depends on your development .env. SQLite in memory needs the pdo_sqlite extension and migrations that work on SQLite."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let config = report?.phpunit {
                Section(tr("Code coverage")) {
                    if config.sourceIncludes.isEmpty {
                        Toggle(tr("Measure the {1} folder (adds <source> to {2})", "\(report?.isLaravel == true ? "app" : "src")", "\(config.file)"), isOn: $options.addCoverageSource)
                    } else {
                        LabeledContent(tr("Measured"), value: config.sourceIncludes.joined(separator: ", "))
                    }
                    coverageDriverRow
                }
            }
    }

    @ViewBuilder
    private var cypressSection: some View {
        let manager = report?.node?.packageManager ?? .npm
        Section {
            if let cypress = report?.framework(.cypress) {
                LabeledContent(tr("Declared"), value: tr("Cypress {1}", "\(cypress.installedVersion ?? cypress.constraint ?? "")"))
                if cypress.binaryPresent {
                    Text(tr("Cypress is installed: its specs are in the Tests page.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle(tr("Install the JavaScript dependencies ({1})", "\(manager.installCommand)"), isOn: $options.installNodeDependencies)
                }
            } else {
                Toggle(tr("Set up Cypress"), isOn: $options.installCypress)
                if options.installCypress {
                    TextField(tr("App address (baseUrl)"), text: $options.cypressBaseURL, prompt: Text("http://localhost:8000"))
                    Toggle(tr("Add an example spec that opens the home page"), isOn: $options.cypressExampleSpec)
                    if options.cypressExampleSpec {
                        Toggle(tr("Run it at the end (the app must be running)"), isOn: $options.runCypressExample)
                    }
                    if report?.isLaravel == true {
                        Toggle(tr("Show the steps for laracasts/cypress (login, factories, a separate database)"), isOn: $options.laravelCypressHelpers)
                    }
                }
            }
        } header: {
            Text(tr("E2E · Cypress"))
        } footer: {
            Text(report?.framework(.cypress) == nil
                 ? tr("Installed with {1} on this Mac, where Cypress runs (also for projects that run PHP in Docker). The first install downloads the Cypress app.", "\(manager.rawValue)")
                 : tr("Commands run on this Mac with {1}.", "\(manager.rawValue)"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var coverageDriverRow: some View {
        if let profile = session.defaultProfile, let id = profile.id, let v = session.validations[id] {
            if v.coverageDrivers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("“{1}” has no coverage driver.", "\(profile.name)")).foregroundStyle(.orange)
                    Text(profile.kind.usesDocker ? tr("Add PCOV to the image (Sail images include it).") : tr("PCOV is the fastest driver for local PHP:"))
                        .font(.caption).foregroundStyle(.secondary)
                    if !profile.kind.usesDocker { CommandBox(command: "pecl install pcov") }
                }
            } else {
                LabeledContent(tr("Driver"), value: v.coverageDrivers.map { $0 == "pcov" ? "PCOV" : "Xdebug" }.joined(separator: ", "))
            }
        } else {
            Button(tr("Check the coverage driver of the default environment")) {
                if let p = session.defaultProfile { Task { await session.validate(p) } }
            }
            .disabled(session.defaultProfile == nil)
        }
    }

    // MARK: Review

    private var review: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
                if plan.isEmpty {
                    NoticeBanner(tone: .success, message: "Nothing to change with these choices.")
                }
                ForEach(Array(plan.enumerated()), id: \.element.id) { i, action in
                    SectionCard("\(i + 1). \(action.title)") {
                        Text(action.detail)
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .detailRow()
                        switch action.kind {
                        case .command(let args):
                            CommandBox(command: args.map(ShellQuoting.quote).joined(separator: " ")).detailRow()
                        case .manual(let text):
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tr("To do yourself")).font(.caption.weight(.semibold)).foregroundStyle(.orange)
                                CommandBox(command: text)
                            }
                            .detailRow()
                        case .writeFile(let path, let before, let after):
                            VStack(alignment: .leading, spacing: 4) {
                                Text(before == nil ? tr("New file {1}", "\(path)") : tr("Changes to {1}", "\(path)")).font(.caption.weight(.semibold))
                                FileDiffView(before: before ?? "", after: after, isNew: before == nil)
                            }
                            .detailRow()
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: Apply

    private var apply: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            ForEach(plan) { action in
                HStack(spacing: DeckMetrics.spacingS) {
                    stateIcon(states[action.id] ?? .pending)
                    Text(action.title)
                    Spacer()
                    if case .failed(let message) = states[action.id] {
                        Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                    } else if case .skipped = states[action.id] {
                        Text(tr("to do yourself")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if finished { resultBanner }
            ScrollView {
                Text(log.suffix(400).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .defaultScrollAnchor(.bottom)
            .background(LogPanelStyle.background, in: RoundedRectangle(cornerRadius: DeckMetrics.controlRadius))
        }
        .padding(20)
    }

    @ViewBuilder
    private var resultBanner: some View {
        let failed = states.values.contains { if case .failed = $0 { true } else { false } }
        if failed {
            NoticeBanner(tone: .error, message: "Stopped at the failing step. Files already changed have a backup; nothing after it was applied.")
        } else if ranCypressExample, let run = session.cypressRun {
            switch run.phase {
            case .queued, .running: NoticeBanner(tone: .info, message: "Running the example spec with Cypress…")
            case .finished(.passed): NoticeBanner(tone: .success, message: "Cypress works: the example spec passed. The specs are in the Tests page.")
            case .finished:
                NoticeBanner(tone: .warning, message: "The example spec did not pass. Is the app running at the baseUrl? The Tests page shows the error and the screenshot.")
            }
        } else if let run = session.currentRun, run.title.contains("TestDeckDiagnosticTest") {
            switch run.status {
            case .passed: NoticeBanner(tone: .success, message: "The test environment works: the diagnostic test passed.")
            case .queued, .running: NoticeBanner(tone: .info, message: "Running the diagnostic test…")
            default: NoticeBanner(tone: .error, message: "The diagnostic test did not pass (\(run.status.title)). The Tests page shows its output.")
            }
        } else {
            NoticeBanner(tone: .success, message: "Done. The project was scanned again.")
        }
    }

    @ViewBuilder
    private func stateIcon(_ s: ActionState) -> some View {
        switch s {
        case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .skipped: Image(systemName: "hand.point.right").foregroundStyle(.orange)
        }
    }

    private func applyPlan() async {
        isApplying = true
        defer { isApplying = false; finished = true }
        let backups = session.backupDirectory
        for action in plan {
            states[action.id] = .running
            switch action.kind {
            case .manual:
                states[action.id] = .skipped
            case .writeFile(let path, _, let after):
                do {
                    if try SetupPlanner.write(path, content: after, root: project.url, backupDirectory: backups) != nil {
                        backupFolder = backups
                        log.append(tr("Saved a backup of {1} in {2}", "\(path)", "\(backups.path)"))
                    }
                    log.append(tr("Wrote {1}", "\(path)"))
                    states[action.id] = .done
                } catch {
                    states[action.id] = .failed(error.localizedDescription)
                    return
                }
            case .command(let args):
                do {
                    let spec = try await session.setupCommandSpec(args)
                    log.append("$ \(spec.commandLine)")
                    let ok = try await stream(spec)
                    states[action.id] = ok ? .done : .failed(tr("Exited with an error, see the log"))
                    if !ok { return }
                } catch {
                    states[action.id] = .failed(error.localizedDescription)
                    log.append(error.localizedDescription)
                    return
                }
            }
        }
        await session.refresh()
        if plan.contains(where: { $0.id == "cypress-example" }), options.runCypressExample {
            do {
                try await session.runCypress(specs: [CypressScaffold.exampleSpec], title: tr("Example spec"))
                ranCypressExample = true
            } catch {
                log.append(tr("Could not run the example spec: {1}", "\(error.localizedDescription)"))
            }
        }
        if plan.contains(where: { $0.id == "diagnostic" }) {
            do {
                try await session.run(.path("tests/Unit/TestDeckDiagnosticTest.php"))
            } catch {
                log.append(tr("Could not run the diagnostic test: {1}", "\(error.localizedDescription)"))
            }
        }
    }

    /// Runs a command, streaming its output into the log. True when it exits with 0.
    private func stream(_ spec: ProcessSpec) async throws -> Bool {
        let handle = try ProcessRunner.start(spec)
        var out = LineSplitter(), err = LineSplitter()
        var ok = false
        for await event in handle.events {
            switch event {
            case .stdout(let d): log += out.append(d).map(ANSI.strip)
            case .stderr(let d): log += err.append(d).map(ANSI.strip)
            case .exited(let r): ok = r.succeeded
            case .started: break
            }
        }
        if let rest = out.flush() { log.append(rest) }
        if let rest = err.flush() { log.append(rest) }
        return ok
    }
}

/// Unified diff of a file change (only changed lines with a little context).
struct FileDiffView: View {
    let before: String
    let after: String
    let isNew: Bool

    var body: some View {
        let lines = TextDiff.lines(expected: before, actual: after)
        let shown = isNew ? lines.filter { $0.kind == .added } : context(lines)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { line in
                HStack(spacing: 6) {
                    Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                        .foregroundStyle(line.kind == .added ? .green : .red)
                        .frame(width: 10)
                    Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(line.kind == .added ? Color.green.opacity(0.13) : line.kind == .removed ? Color.red.opacity(0.13) : .clear)
                .foregroundStyle(line.kind == .same ? Color.secondary : Color.primary)
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.vertical, 6)
        .background(DeckStyle.current.codeBackground, in: RoundedRectangle(cornerRadius: DeckMetrics.chipRadius))
    }

    /// Changed lines plus two lines of context around them.
    private func context(_ lines: [TextDiff.Line]) -> [TextDiff.Line] {
        let changed = lines.indices.filter { lines[$0].kind != .same }
        let keep = Set(changed.flatMap { max(0, $0 - 2)...min(lines.count - 1, $0 + 2) })
        return lines.indices.filter(keep.contains).map { lines[$0] }
    }
}
