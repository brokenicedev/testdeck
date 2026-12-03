import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

enum E2EFormat {
    static func duration(_ ms: Double) -> String {
        ms < 1000 ? tr("{1} ms", "\(Int(ms))") : String(format: "%.1f s", ms / 1000)
    }
}

/// A Cypress run waiting for the database confirmation.
struct E2EPendingRun: Identifiable {
    let id = UUID()
    let specs: [String]?
    /// Selected tests when only some tests of the specs run.
    var only: [DiscoveredTest]? = nil
    let title: String
    let risk: CypressEnvironmentCheck.State
    let resetting: [String]
}

/// Compact Cypress line above the Test Explorer list: the app under test, where the specs
/// that reset the database write, and Open Cypress.
struct E2EStrip: View {
    @Environment(AppState.self) private var appState
    let session: ProjectSession
    let catalog: CypressCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack(spacing: DeckMetrics.spacingM) {
                Image(systemName: "macwindow.and.cursorarrow").foregroundStyle(DeckStyle.accent)
                Text(tr("Cypress {1}", "\(session.report?.framework(.cypress)?.installedVersion ?? "")")).font(.callout.weight(.semibold))
                Divider().frame(height: 16)
                appUnderTest
                Divider().frame(height: 16)
                database
                Spacer(minLength: 0)
                Button {
                    Task {
                        do { try await session.openCypress() }
                        catch { appState.show(.error, error.localizedDescription) }
                    }
                } label: {
                    Label(tr("Open Cypress"), systemImage: "macwindow")
                }
                .buttonStyle(.deckOutline())
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!session.hasCypressBinary)
                .help(tr("Open the interactive Cypress app (cypress open) to run and debug specs in a browser (⇧⌘O)"))
            }
            .padding(.horizontal, DeckMetrics.spacingL)
            .padding(.vertical, DeckMetrics.spacingS)
            .deckCard()
            if let check = session.cypressEnvironment {
                if check.isSwapped, session.cypressRun?.isActive != true {
                    HStack(spacing: DeckMetrics.spacingM) {
                        NoticeBanner(tone: .warning, message: ".env is the Cypress one and the development file is in .env.backup: a Cypress run ended before restoring it (or one is running outside TestDeck).")
                        Button(tr("Restore .env")) {
                            do { try session.restoreDevelopmentEnv() }
                            catch { appState.show(.error, error.localizedDescription) }
                        }
                        .buttonStyle(.deckOutline(accent: .orange))
                    }
                }
                if !check.isSafe {
                    NoticeBanner(tone: .error, message: Self.riskMessage(check.state, catalog: catalog))
                }
            }
            if !session.hasCypressBinary {
                let manager = session.report?.node?.packageManager ?? .npm
                HStack(spacing: DeckMetrics.spacingM) {
                    switch session.nodeInstall {
                    case .failed(let message):
                        NoticeBanner(tone: .error, message: message)
                    case .running:
                        NoticeBanner(tone: .info, message: "Running \(manager.installCommand)… The first install also downloads the Cypress app.")
                    case .idle:
                        NoticeBanner(tone: .warning, message: "Cypress is in package.json but not in node_modules: install the dependencies to run the E2E specs.")
                    }
                    Button {
                        Task { await session.installNodeDependencies() }
                    } label: {
                        if session.nodeInstall == .running {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(tr("Install Dependencies"))
                        }
                    }
                    .buttonStyle(.deckOutline(accent: DeckStyle.accent))
                    .disabled(session.nodeInstall == .running)
                    .help(tr("Runs {1} in the project folder on this Mac", "\(manager.installCommand)"))
                }
            }
        }
        .task(id: catalog.config.baseUrl) { await session.checkBaseURL() }
    }

    @ViewBuilder
    private var appUnderTest: some View {
        if let base = catalog.config.baseUrl {
            HStack(spacing: 6) {
                switch session.baseURLState {
                case .checking, .unknown: ProgressView().controlSize(.mini)
                case .reachable: StatusDot(color: .green)
                case .unreachable: StatusDot(color: .red)
                }
                Text(base).font(.callout.monospaced())
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Button {
                    Task { await session.checkBaseURL() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.deckIcon())
                .help(tr("Check again"))
            }
        } else {
            Text(tr("No baseUrl")).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var caption: String {
        switch session.baseURLState {
        case .unknown, .checking: tr("checking…")
        case .reachable(let status, _): tr("up (HTTP {1})", "\(status)")
        case .unreachable: tr("not reachable: start the app first")
        }
    }

    @ViewBuilder
    private var database: some View {
        switch session.cypressEnvironment?.state {
        case .isolated(let db)?:
            Label {
                Text(LocalizedStringKey(tr("Specs reset **{1}**", "\(db)"))).font(.callout)
            } icon: {
                Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
            }
            .help(tr("During a Cypress run .env.cypress is switched in: the specs that reset the database use {1}, and the app at the base URL uses it until the run ends.", "\(db)"))
        case .notNeeded?, nil:
            Text(tr("No spec resets the database")).font(.callout).foregroundStyle(.secondary)
        default:
            Label(tr("Development database at risk"), systemImage: "exclamationmark.shield.fill")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    static func riskMessage(_ state: CypressEnvironmentCheck.State, catalog: CypressCatalog) -> String {
        let count = catalog.specs.filter { catalog.databaseResetFiles.contains($0.file) }.count
        let app = catalog.config.baseUrl ?? tr("the base URL")
        let base = count == 0 ? tr("The Cypress support file resets the database of the app at {1}", app)
            : trCount(count, one: "{1} Cypress spec resets the database of the app at {2}", other: "{1} Cypress specs reset the database of the app at {2}", app)
        switch state {
        case .missingEnvFile:
            return base + tr(", and there is no .env.cypress: they would wipe the development database. Create .env.cypress with a separate DB_DATABASE.")
        case .sameDatabase(let db):
            return base + tr(", and .env.cypress uses the same database as .env ({1}). Give it a separate DB_DATABASE.", "\(db)")
        case .swapNotWired:
            return base + tr(", but nothing switches .env.cypress in: the support file must call cy.task('activateCypressEnvFile') in before() and 'activateLocalEnvFile' in after().")
        default:
            return base + "."
        }
    }
}

/// Inspector for a Cypress or Vitest / Jest container node (file, folder, describe).
struct E2ENodeInspector: View {
    let node: TestTreeNode
    let session: ProjectSession
    let onRun: () -> Void

    var body: some View {
        let tests = node.tests
        let isJS = node.isJSUnit
        let runner = isJS ? session.jsUnit?.framework.displayName ?? "Node" : node.isPlaywright ? "Playwright" : "Cypress"
        let source = isJS ? session.jsUnitResults : node.isPlaywright ? session.playwrightResults : session.cypressResults
        let results = tests.compactMap { source[$0.id] }
        let canRun = isJS ? session.hasJSUnitBinary : node.isPlaywright ? session.hasPlaywrightBinary : session.hasCypressBinary
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            Text(node.name).font(.headline)
            if let file = node.file { Text(file).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack(spacing: 6) {
                CountPill(results.filter { $0.status == .passed }.count, "passed", systemImage: "checkmark", color: .green)
                CountPill(results.filter { $0.status == .failed }.count, "failed", systemImage: "xmark", color: .red)
                CountPill(tests.count - results.count, tr("not run"), systemImage: "circle", color: .gray)
            }
            Button(action: onRun) {
                Label(node.kind == .suite ? (isJS ? tr("Run All JS Tests") : tr("Run All E2E Specs")) : tr("Run with {1}", "\(runner)"), systemImage: "play.fill")
            }
            .buttonStyle(.deckOutline())
            .disabled(session.isAnyRunActive || !canRun)
            Text(tr("{1} runs whole {2} files here: running a test or a describe runs every test of its file.", "\(runner)", "\(isJS ? "test" : "spec")"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(DeckMetrics.spacingL)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Result of the selected test: error, stack, failure screenshots.
struct E2EInspector: View {
    let outcome: CypressOutcome
    let root: URL
    let onOpen: (String, Int?) -> Void
    /// Playwright: opens the trace viewer.
    var onOpenTrace: ((String) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
                HStack(spacing: DeckMetrics.spacingS) {
                    Image(systemName: symbol).foregroundStyle(color).font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(outcome.fullTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let trace = outcome.trace, let onOpenTrace {
                    Button { onOpenTrace(trace) } label: {
                        Label(tr("Open Trace"), systemImage: "film.stack")
                    }
                    .buttonStyle(.deckOutline(accent: DeckStyle.accent))
                    .help(tr("Open Playwright's trace viewer: every action, DOM snapshot, network request and console message of the failed attempt"))
                }
                if let message = outcome.message {
                    Text(message)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(DeckMetrics.spacingS)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(outcome.screenshots, id: \.self) { path in
                    let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
                    if let image = NSImage(contentsOf: url) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                        }
                        .buttonStyle(.plain)
                        .help(tr("Open the screenshot"))
                    }
                }
                if let details = outcome.details {
                    Text(details)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let line = Self.specLine(outcome.details, file: outcome.file) {
                    Button(tr("Open {1} at line {2}", "\((outcome.file as NSString).lastPathComponent)", "\(line)")) { onOpen(outcome.file, line) }
                        .buttonStyle(.deckOutline())
                }
            }
            .padding(DeckMetrics.spacingL)
        }
        .deckCard()
    }

    private var caption: String {
        var parts = [(outcome.file as NSString).lastPathComponent]
        if let ms = outcome.durationMs { parts.append(E2EFormat.duration(ms)) }
        return parts.joined(separator: " · ")
    }

    private var symbol: String {
        switch outcome.status {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .pending: "minus.circle"
        }
    }

    private var color: Color {
        switch outcome.status {
        case .passed: .green
        case .failed: .red
        case .pending: .secondary
        }
    }

    /// "…/orders.cy.js:15:19" in the stack: the failing line of the spec.
    static func specLine(_ details: String?, file: String) -> Int? {
        guard let details else { return nil }
        let name = NSRegularExpression.escapedPattern(for: (file as NSString).lastPathComponent)
        guard let regex = try? NSRegularExpression(pattern: name + #":(\d+):\d+"#),
              let m = regex.firstMatch(in: details, range: NSRange(details.startIndex..., in: details)),
              let r = Range(m.range(at: 1), in: details) else { return nil }
        return Int(details[r])
    }
}

/// Confirmation before specs that reset the database run without a separate test database.
struct E2EDatabaseConfirmation: View {
    let pending: E2EPendingRun
    let onCancel: () -> Void
    let onRun: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            HStack(spacing: DeckMetrics.spacingM) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("These specs can wipe the development database")).font(.title3.weight(.semibold))
                    Text(pending.title).foregroundStyle(.secondary)
                }
            }
            Text(reason).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(pending.resetting.prefix(8), id: \.self) { Text(($0 as NSString).lastPathComponent).font(.callout.monospaced()) }
                if pending.resetting.count > 8 { Text(tr("and {1} more", "\(pending.resetting.count - 8)")).font(.callout).foregroundStyle(.secondary) }
            }
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(tr("Run Anyway"), role: .destructive, action: onRun)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var reason: String {
        switch pending.risk {
        case .missingEnvFile: tr("There is no .env.cypress, so they run against the database in .env.")
        case .sameDatabase(let db): ".env.cypress uses the same database as .env (\(db))."
        case .swapNotWired: ".env.cypress exists, but the support file never switches it in (activateCypressEnvFile)."
        default: tr("TestDeck cannot confirm that they use a separate test database.")
        }
    }
}

