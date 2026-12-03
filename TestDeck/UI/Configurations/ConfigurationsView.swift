import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit
import UniformTypeIdentifiers

/// Saved run configurations: named sequences of steps run with one click. Test steps only:
/// one test run. With Pint, PHPStan, commands or the Quality Gate: a pipeline.
struct ConfigurationsView: View {
    let project: Project
    let session: ProjectSession
    @Environment(AppState.self) private var appState
    @State private var editing: RunConfiguration?
    @State private var deleting: RunConfiguration?

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("A configuration runs its steps in order: tests, e.g. Unit then Feature, and also Pint, PHPStan or a command, ending with the Quality Gate if you want."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(tr("Import…"), action: importFile)
                    .buttonStyle(.deckOutline)
                if !session.configurations.contains(where: { $0.name == RunConfiguration.preCommitName }) {
                    Button {
                        perform { try session.saveConfiguration(session.newPreCommitCheck()) }
                    } label: {
                        Label(tr("Add Pre-commit Check"), systemImage: "checkmark.seal")
                    }
                    .buttonStyle(.deckOutline)
                    .help(tr("A pipeline with Pint, PHPStan (when the project has them) and all the tests, then the Quality Gate"))
                }
                Button {
                    editing = RunConfiguration(projectId: session.projectID, name: "", steps: [.init(scope: .all)])
                } label: {
                    Label(tr("New Configuration"), systemImage: "plus")
                }
                .buttonStyle(.deckOutline(accent: DeckStyle.accent))
            }

            if let pipeline = session.pipelineRun {
                PipelineRunCard(state: pipeline, session: session)
            }
            if session.configurations.isEmpty {
                ContentUnavailableView {
                    Label(tr("No run configurations"), systemImage: "list.bullet.rectangle")
                } description: {
                    Text(tr("Examples: “Unit + Feature”, “Smoke” (a group), “Billing” (a folder), “Pre-commit”."))
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .deckCard()
            }
            ForEach(session.configurations) { c in
                ConfigurationCard(configuration: c, session: session,
                                  onEdit: { editing = c },
                                  onDuplicate: { perform { try session.duplicateConfiguration(c) } },
                                  onExport: { export(c) },
                                  onDelete: { deleting = c })
            }
        }
        .sheet(item: $editing) { c in
            ConfigurationEditorSheet(configuration: c, session: session)
        }
        .confirmationDialog(tr("Delete “{1}”?", "\(deleting?.name ?? "")"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { c in
            Button(tr("Delete"), role: .destructive) { perform { try session.deleteConfiguration(c) } }
        } message: { _ in
            Text(tr("Runs already in the History are kept."))
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { appState.show(.error, error.localizedDescription) }
    }

    private func export(_ c: RunConfiguration) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(c.name).testdeck.json"
        panel.message = tr("The file contains the steps and the profile name: no paths of this Mac, no secrets.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            try session.exportConfiguration(c).write(to: url, options: .atomic)
            appState.show(.success, tr("Exported “{1}”.", "\(c.name)"))
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        perform {
            for url in panel.urls { try session.importConfiguration(try Data(contentsOf: url)) }
            appState.show(.success, panel.urls.count == 1 ? tr("Configuration imported.") : tr("{1} configurations imported.", "\(panel.urls.count)"))
        }
    }
}

private struct ConfigurationCard: View {
    let configuration: RunConfiguration
    let session: ProjectSession
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void
    @Environment(AppState.self) private var appState

    private var profileName: String {
        session.profiles.first { $0.id == configuration.profileId }?.name ?? tr("Default profile ({1})", "\(session.defaultProfile?.name ?? tr("none"))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingS) {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(DeckStyle.accent)
                Text(configuration.name).font(.headline)
                HeaderBadge(trCount(configuration.steps.count, one: "{1} step", other: "{1} steps"), systemImage: "square.stack")
                if configuration.stopOnFailure && configuration.steps.count > 1 {
                    HeaderBadge(tr("Stops at first failure"), systemImage: "hand.raised")
                }
                if configuration.collectCoverage {
                    HeaderBadge(tr("Coverage"), systemImage: "chart.bar.doc.horizontal")
                }
                if configuration.applyGate {
                    HeaderBadge(tr("Quality Gate"), systemImage: "checkmark.seal")
                }
                Spacer()
                Button {
                    Task {
                        if configuration.isPipeline {
                            session.runPipeline(configuration)
                        } else {
                            do { try await session.run(configuration: configuration) }
                            catch { appState.show(.error, error.localizedDescription) }
                        }
                    }
                } label: {
                    Label(tr("Run"), systemImage: "play.fill")
                }
                .buttonStyle(.deckOutline(accent: .green, compact: true))
                .disabled(session.isRunning || session.pipelineRun?.isActive == true || (session.defaultProfile == nil && configuration.profileId == nil)
                          || (configuration.steps.contains { $0.kind == .tests } && session.catalog?.runner == nil))
                Button(tr("Edit…"), action: onEdit)
                    .buttonStyle(.deckOutline(compact: true))
                Menu {
                    Button(tr("Duplicate"), action: onDuplicate)
                    Button(tr("Export…"), action: onExport)
                    Divider()
                    Button(tr("Delete…"), role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(DeckMetrics.spacingL)
            Divider()
            ForEach(Array(configuration.steps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: DeckMetrics.spacingS) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(DeckStyle.accent.opacity(0.15), in: Circle())
                    Image(systemName: step.symbol).foregroundStyle(.secondary).frame(width: 16)
                    Text(step.title)
                    if step.name != nil, step.kind == .tests { Text(step.scope.title).font(.caption).foregroundStyle(.secondary) }
                    if step.name != nil, step.kind == .command, let c = step.command {
                        Text(c).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if !step.extraArguments.isEmpty {
                        Text(step.extraArguments.joined(separator: " "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .detailRow()
            }
            if configuration.applyGate {
                HStack(spacing: DeckMetrics.spacingS) {
                    Image(systemName: "checkmark.seal")
                        .frame(width: 20, height: 20)
                        .foregroundStyle(DeckStyle.accent)
                    Text(tr("Quality Gate")).foregroundStyle(.secondary)
                    Spacer()
                }
                .detailRow()
            }
            InfoRow(title: tr("Environment"), value: profileName)
        }
        .deckCard()
    }
}

extension RunConfiguration.Step {
    var symbol: String {
        switch kind {
        case .tests: scope.symbol
        case .pint: "paintbrush.pointed"
        case .phpstan: "magnifyingglass.circle"
        case .command: "terminal"
        case .jsTests: "curlybraces"
        }
    }
}

extension RunScope {
    var symbol: String {
        switch self {
        case .all: "square.stack.3d.up.fill"
        case .suite: "square.stack.3d.up"
        case .path: "folder"
        case .group: "tag"
        case .tests: "checklist"
        }
    }
}

// MARK: - Editor

/// Create / edit a configuration: name, environment, steps (scope + extra arguments), order.
struct ConfigurationEditorSheet: View {
    @State var configuration: RunConfiguration
    let session: ProjectSession
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(configuration.id == nil ? tr("New Run Configuration") : tr("Edit Run Configuration"))
                .font(.headline)
                .padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField(tr("Name"), text: $configuration.name, prompt: Text(tr("e.g. Unit + Feature")))
                    // Non-optional tags (see DESIGN_SYSTEM.md §5b): -1 means "the default profile".
                    Picker(tr("Environment"), selection: Binding(get: { configuration.profileId ?? -1 },
                                                             set: { configuration.profileId = $0 == -1 ? nil : $0 })) {
                        Text(tr("Default profile ({1})", "\(session.defaultProfile?.name ?? tr("none"))")).tag(Int64(-1))
                        ForEach(session.profiles) { p in Text(p.name).tag(p.id ?? -2) }
                    }
                    Toggle(tr("Stop at the first failing step"), isOn: $configuration.stopOnFailure)
                    Toggle(tr("Collect code coverage"), isOn: $configuration.collectCoverage)
                    Toggle(tr("Finish with the Quality Gate"), isOn: $configuration.applyGate)
                }
                Section {
                    ForEach($configuration.steps) { $step in
                        StepEditor(step: $step, session: session,
                                   index: configuration.steps.firstIndex { $0.id == step.id } ?? 0,
                                   count: configuration.steps.count,
                                   move: { move(step.id, by: $0) },
                                   remove: { configuration.steps.removeAll { $0.id == step.id } })
                    }
                    Menu {
                        Button(tr("Tests")) { configuration.steps.append(.init(scope: .all)) }
                        Button(tr("Code style (Pint)")) { configuration.steps.append(.init(kind: .pint)) }
                        Button(tr("Static analysis (PHPStan)")) { configuration.steps.append(.init(kind: .phpstan)) }
                        Button(tr("JavaScript tests ({1})", "\(session.jsUnit?.framework.displayName ?? "Vitest / Jest")")) { configuration.steps.append(.init(kind: .jsTests)) }
                        Button(tr("Command")) { configuration.steps.append(.init(kind: .command, command: "")) }
                    } label: {
                        Label(tr("Add Step"), systemImage: "plus")
                    }
                    .fixedSize()
                } header: {
                    Text(tr("Steps, in order"))
                } footer: {
                    Text(tr("Test steps run the project's test runner; extra arguments are passed as they are, e.g. --stop-on-failure. Pint only checks (it never rewrites files), PHPStan only reads the code. JavaScript tests run Vitest or Jest on this Mac. Commands run in the project folder on this Mac, e.g. npm run build."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error {
                NoticeBanner(tone: .error, message: error).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(tr("Save")) {
                    do {
                        try session.saveConfiguration(configuration)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 600, height: 640)
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = configuration.steps.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard configuration.steps.indices.contains(j) else { return }
        configuration.steps.swapAt(i, j)
    }
}

private struct StepEditor: View {
    @Binding var step: RunConfiguration.Step
    let session: ProjectSession
    let index: Int
    let count: Int
    let move: (Int) -> Void
    let remove: () -> Void

    enum Kind: String, CaseIterable {
        case all = "All tests", suite = "Suite", path = "Folder or file", group = "Group", tests = "Selected tests"
        var title: String {
            switch self {
            case .all: tr("All tests")
            case .suite: tr("Suite")
            case .path: tr("Folder or file")
            case .group: tr("Group")
            case .tests: tr("Selected tests")
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            switch step.scope {
            case .all: .all
            case .suite: .suite
            case .path: .path
            case .group: .group
            case .tests: .tests
            }
        } set: { new in
            switch new {
            case .all: step.scope = .all
            case .suite: step.scope = .suite(session.catalog?.suites.first?.name ?? "")
            case .path: step.scope = .path("tests")
            case .group: step.scope = .group(session.catalog?.allGroups.first ?? "")
            case .tests: step.scope = .tests([])
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingS) {
            HStack {
                Text(tr("Step {1}", "\(index + 1)")).font(.subheadline.weight(.semibold))
                Spacer()
                Button { move(-1) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.borderless).disabled(index == 0).help(tr("Move up"))
                Button { move(1) } label: { Image(systemName: "arrow.down") }
                    .buttonStyle(.borderless).disabled(index == count - 1).help(tr("Move down"))
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                    .buttonStyle(.borderless).disabled(count == 1).help(tr("Remove step"))
            }
            Picker(tr("Type"), selection: $step.kind) {
                Text(tr("Tests")).tag(RunConfiguration.Step.Kind.tests)
                Text(tr("Code style (Pint)")).tag(RunConfiguration.Step.Kind.pint)
                Text(tr("Static analysis (PHPStan)")).tag(RunConfiguration.Step.Kind.phpstan)
                Text(tr("JavaScript tests")).tag(RunConfiguration.Step.Kind.jsTests)
                Text(tr("Command")).tag(RunConfiguration.Step.Kind.command)
            }
            switch step.kind {
            case .tests:
                Picker(tr("Run"), selection: kind) {
                    ForEach(Kind.allCases, id: \.self) { k in
                        if k != .tests || kind.wrappedValue == .tests { Text(k.title).tag(k) }
                    }
                }
                scopeValue
                TextField(tr("Label"), text: Binding(get: { step.name ?? "" }, set: { step.name = $0.isEmpty ? nil : $0 }),
                          prompt: Text(step.scope.title))
                TextField(tr("Extra arguments"), text: Binding(get: { step.extraArguments.joined(separator: " ") },
                                                           set: { step.extraArguments = $0.split(separator: " ").map(String.init) }),
                          prompt: Text(tr("e.g. --stop-on-failure")))
                    .font(.body.monospaced())
            case .command:
                TextField(tr("Command"), text: Binding(get: { step.command ?? "" }, set: { step.command = $0 }),
                          prompt: Text(tr("e.g. npm run build")))
                    .font(.body.monospaced())
                TextField(tr("Label"), text: Binding(get: { step.name ?? "" }, set: { step.name = $0.isEmpty ? nil : $0 }),
                          prompt: Text(tr("Shown instead of the command")))
            case .pint:
                if !session.hasPint { Text(tr("Pint is not installed: the step will be skipped.")).font(.caption).foregroundStyle(.orange) }
            case .phpstan:
                if !session.hasPHPStan { Text(tr("PHPStan is not installed: the step will be skipped.")).font(.caption).foregroundStyle(.orange) }
            case .jsTests:
                if let js = session.jsUnit {
                    Text(tr("Every {1} test, on this Mac.", "\(js.framework.displayName)")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(tr("The project has no Vitest or Jest: the step will be skipped.")).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var scopeValue: some View {
        switch step.scope {
        case .suite(let name):
            Picker(tr("Suite"), selection: Binding(get: { name }, set: { step.scope = .suite($0) })) {
                ForEach(session.catalog?.suites ?? []) { Text($0.name).tag($0.name) }
                if !(session.catalog?.suites.contains { $0.name == name } ?? false) { Text(name.isEmpty ? "—" : name).tag(name) }
            }
        case .path(let path):
            HStack {
                TextField(tr("Path"), text: Binding(get: { path }, set: { step.scope = .path($0) }), prompt: Text("tests/Feature/Billing"))
                    .font(.body.monospaced())
                Button(tr("Choose…")) { choosePath() }
            }
        case .group(let name):
            let groups = session.catalog?.allGroups ?? []
            if groups.isEmpty {
                TextField(tr("Group"), text: Binding(get: { name }, set: { step.scope = .group($0) }))
            } else {
                Picker(tr("Group"), selection: Binding(get: { name }, set: { step.scope = .group($0) })) {
                    ForEach(groups, id: \.self) { Text($0).tag($0) }
                    if !groups.contains(name) { Text(name.isEmpty ? "—" : name).tag(name) }
                }
            }
        case .tests(let tests):
            LabeledContent(tr("Tests"), value: tests.isEmpty ? tr("None") : "\(tests.count): \(tests.prefix(3).map(\.name).joined(separator: ", "))\(tests.count > 3 ? "…" : "")")
        case .all:
            EmptyView()
        }
    }

    /// Folder or file inside the project, stored relative to its root.
    private func choosePath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.directoryURL = session.root.appendingPathComponent("tests")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let root = session.root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root) { step.scope = .path(String(path.dropFirst(root.count))) }
    }
}
