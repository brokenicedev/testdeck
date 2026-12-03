import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Bottom panel of the Tests page: output of the current / last run (LaraDeck's LogPanel).
struct ConsolePanel: View {
    let session: ProjectSession
    @State private var stream: StreamFilter = .all

    enum StreamFilter: String, CaseIterable {
        case all = "All", stdout = "Output", stderr = "Errors"
        var title: String {
            switch self {
            case .all: tr("All")
            case .stdout: tr("Output")
            case .stderr: tr("Errors")
            }
        }
    }

    var body: some View {
        LogPanel(title: tr("Console"), storageKey: "consolePanel", onClear: session.currentRun.map { run in { run.clearConsole() } }) {
            HStack(spacing: DeckMetrics.spacingS) {
                if let run = session.currentRun {
                    RunStatusLabel(run: run)
                }
                Picker(tr("Stream"), selection: $stream) {
                    ForEach(StreamFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                if let run = session.currentRun {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([run.outputDirectory.appendingPathComponent("stdout.log")])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LogPanelStyle.secondary)
                    .help(tr("Show the raw output files in Finder"))
                }
            }
        } content: {
            if session.playwrightRunIsLatest, let pw = session.playwrightRun {
                VStack(spacing: 0) {
                    CommandStrip(command: pw.commandLine)
                    ScrollView {
                        Text(pw.output.isEmpty ? tr("Starting Playwright…") : pw.output)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(LogPanelStyle.foreground)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DeckMetrics.rowPaddingH)
                    }
                    .defaultScrollAnchor(.bottom)
                }
            } else if session.jsUnitRunIsLatest, let js = session.jsUnitRun {
                VStack(spacing: 0) {
                    CommandStrip(command: js.commandLine)
                    ScrollView {
                        Text(js.output.isEmpty ? tr("Starting {1}…", "\(js.framework.displayName)") : ANSI.strip(js.output))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(LogPanelStyle.foreground)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DeckMetrics.rowPaddingH)
                    }
                    .defaultScrollAnchor(.bottom)
                }
            } else if session.cypressRunIsLatest, let cypress = session.cypressRun {
                VStack(spacing: 0) {
                    CommandStrip(command: cypress.commandLine)
                    ScrollView {
                        Text(cypress.output.isEmpty ? tr("Starting Cypress…") : cypress.output)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(LogPanelStyle.foreground)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DeckMetrics.rowPaddingH)
                    }
                    .defaultScrollAnchor(.bottom)
                }
            } else if let run = session.currentRun {
                VStack(spacing: 0) {
                    CommandStrip(command: run.commandLine)
                    ConsoleText(run: run, stream: stream)
                }
            } else {
                Text(tr("Run a test, a file or a suite to see its output here."))
                    .font(.callout)
                    .foregroundStyle(LogPanelStyle.secondary)
                    .padding(DeckMetrics.rowPaddingH)
            }
        }
    }
}

private struct RunStatusLabel: View {
    let run: TestRunState

    var body: some View {
        HStack(spacing: 5) {
            RunStatusIcon(runStatus, size: 11)
            Text(run.status.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LogPanelStyle.foreground)
            Text("· \(run.title) · \(run.profileName)\(duration)")
                .font(.system(size: 11))
                .foregroundStyle(LogPanelStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var duration: String {
        guard let d = run.duration else { return "" }
        let seconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        return String(format: " · %.1fs", seconds)
    }

    private var runStatus: RunStatus {
        switch run.status {
        case .queued: .queued
        case .running: .running
        case .passed: .passed
        case .failed: .failed
        case .runnerError, .couldNotRun, .timedOut: .error
        case .cancelled: .cancelled
        }
    }
}

/// The exact command, with Copy.
private struct CommandStrip: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LogPanelStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button(copied ? tr("Copied") : tr("Copy command")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(LogPanelStyle.secondary)
        }
        .padding(.horizontal, DeckMetrics.rowPaddingH)
        .padding(.vertical, 6)
        .background(LogPanelStyle.headerBackground.opacity(0.5))
    }
}

/// Monospaced output; stderr in red, TestDeck's own lines dimmed. Shows the last
/// `TestRunState.displayLimit` lines (the files keep everything).
private struct ConsoleText: View {
    let run: TestRunState
    let stream: ConsolePanel.StreamFilter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if run.totalLines > run.lines.count {
                    Text(tr("… {1} earlier lines are in the output files.", "\(run.totalLines - run.lines.count)"))
                        .foregroundStyle(LogPanelStyle.secondary)
                }
                Text(attributed)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, DeckMetrics.rowPaddingH)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        let lines = run.lines.filter { line in
            switch stream {
            case .all: true
            case .stdout: line.stream == .stdout
            case .stderr: line.stream == .stderr
            }
        }
        for (index, line) in lines.enumerated() {
            var part = AttributedString((index == 0 ? "" : "\n") + line.text)
            switch line.stream {
            case .stderr: part.foregroundColor = Color(red: 1, green: 0.42, blue: 0.4)
            case .info: part.foregroundColor = LogPanelStyle.secondary
            case .stdout:
                switch LogLineTone(line.text) {
                case .error: part.foregroundColor = Color(red: 1, green: 0.42, blue: 0.4)
                case .warning: part.foregroundColor = Color(red: 1, green: 0.72, blue: 0.3)
                case .normal: part.foregroundColor = LogPanelStyle.foreground
                }
            }
            result += part
        }
        if lines.isEmpty {
            var empty = AttributedString(run.isActive ? tr("Waiting for output…") : tr("No output."))
            empty.foregroundColor = LogPanelStyle.secondary
            return empty
        }
        return result
    }
}
