import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Execution profiles of a project: where tests run (local PHP, Sail, Compose, container),
/// with "Validate" to check the environment before running anything.
struct EnvironmentsView: View {
    let project: Project
    let session: ProjectSession
    @Environment(AppState.self) private var appState
    @State private var editing: ExecutionProfile?
    @State private var deleting: ExecutionProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingL) {
            HStack {
                Text("Execution profiles decide where tests run. TestDeck runs php through the selected profile, so the version is always the one you chose.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Menu {
                    ForEach(ExecutionProfile.Kind.allCases, id: \.self) { kind in
                        Button(kind.displayName) { editing = newProfile(kind) }
                    }
                } label: {
                    Label("New Profile", systemImage: "plus")
                }
                .fixedSize()
                Button {
                    Task { for p in session.profiles { await session.validate(p) } }
                } label: {
                    Label("Validate All", systemImage: "checkmark.shield")
                }
                .buttonStyle(.deckOutline)
                .disabled(session.profiles.isEmpty || !session.validating.isEmpty)
            }

            if session.profiles.isEmpty {
                ContentUnavailableView {
                    Label("No execution profiles", systemImage: "server.rack")
                } description: {
                    Text(session.report == nil ? "Scanning the project…"
                         : "TestDeck found no PHP or Docker environment for this project. Create a profile with New Profile.")
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            }
            ForEach(session.profiles) { profile in
                ProfileCard(profile: profile, session: session,
                            onEdit: { editing = profile },
                            onDuplicate: { editing = duplicate(profile) },
                            onDelete: { deleting = profile })
            }
        }
        .sheet(item: $editing) { profile in
            ProfileEditorSheet(profile: profile, session: session)
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { profile in
            Button("Delete", role: .destructive) {
                do { try session.delete(profile) } catch { appState.show(.error, error.localizedDescription) }
            }
        } message: { _ in
            Text("Only TestDeck's profile is deleted. Containers and PHP installations are not touched.")
        }
    }

    private func newProfile(_ kind: ExecutionProfile.Kind) -> ExecutionProfile {
        var p = ExecutionProfile(projectId: session.projectID, name: kind.displayName, kind: kind)
        switch kind {
        case .sail:
            p.service = "laravel.test"; p.containerUser = "sail"; p.containerPath = "/var/www/html"
        case .dockerCompose:
            p.service = session.report?.docker.services.first; p.containerPath = "/var/www/html"
        case .dockerContainer:
            p.containerPath = "/var/www/html"
        case .local:
            break
        }
        return p
    }

    private func duplicate(_ profile: ExecutionProfile) -> ExecutionProfile {
        var copy = profile
        copy.id = nil
        copy.isDefault = false
        copy.name = "\(profile.name) copy"
        copy.createdAt = Date()
        return copy
    }
}

// MARK: - Card

private struct ProfileCard: View {
    let profile: ExecutionProfile
    let session: ProjectSession
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    @Environment(AppState.self) private var appState
    @State private var command: String?

    private var validation: ValidationResult? { profile.id.flatMap { session.validations[$0] } }
    private var isValidating: Bool { profile.id.map(session.validating.contains) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingS) {
                Image(systemName: profile.kind.usesDocker ? "shippingbox" : "terminal")
                    .foregroundStyle(DeckStyle.accent)
                Text(profile.name).font(.headline)
                HeaderBadge(profile.kind.displayName, systemImage: profile.kind.usesDocker ? "cube" : "desktopcomputer")
                if profile.isDefault {
                    HeaderBadge("Default", systemImage: "star.fill", tint: .yellow)
                }
                if let validation {
                    HeaderBadge(validation.hasErrors ? "Problems" : "Ready",
                                systemImage: validation.hasErrors ? "xmark.circle.fill" : "checkmark.circle.fill",
                                tint: validation.hasErrors ? .red : .green)
                }
                Spacer()
                Button {
                    Task { await session.validate(profile) }
                } label: {
                    if isValidating {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Validate", systemImage: "checkmark.shield")
                    }
                }
                .buttonStyle(.deckOutline(compact: true))
                .disabled(isValidating)
                Button("Edit…", action: onEdit)
                    .buttonStyle(.deckOutline(compact: true))
                Menu {
                    if !profile.isDefault {
                        Button("Make Default") {
                            do { try session.makeDefault(profile) } catch { appState.show(.error, error.localizedDescription) }
                        }
                    }
                    Button("Duplicate…", action: onDuplicate)
                    Divider()
                    Button("Delete…", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(DeckMetrics.spacingL)

            Divider()
            InfoRow(title: "Runs", value: profile.summary)
            if profile.kind.usesDocker {
                InfoRow(title: "Project path in container", value: profile.containerPath ?? "/var/www/html", monospaced: true)
            }
            if !profile.preCommands.isEmpty {
                InfoRow(title: "Before tests", value: profile.preCommands.joined(separator: "\n"), monospaced: true)
            }
            if !profile.postCommands.isEmpty {
                InfoRow(title: "After tests", value: profile.postCommands.joined(separator: "\n"), monospaced: true)
            }
            if !profile.environment.isEmpty {
                InfoRow(title: "Environment", value: profile.environment.keys.sorted().map { "\($0)=\(profile.environment[$0]!)" }.joined(separator: "\n"),
                        monospaced: true)
            }
            if let command {
                VStack(alignment: .leading, spacing: DeckMetrics.spacingXS) {
                    Text("Test command").foregroundStyle(.secondary)
                    CommandBox(command: command)
                }
                .detailRow()
            }
            if let validation {
                ForEach(validation.checks) { check in
                    CheckRow(check: check)
                }
                Text("Validated \(validation.date.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DeckMetrics.rowPaddingH)
                    .padding(.vertical, DeckMetrics.spacingS)
            }
        }
        .deckCard()
        .task(id: profile) { await loadCommand() }
    }

    /// The command TestDeck will use to run the whole suite with this profile.
    private func loadCommand() async {
        guard let report = session.report, let runner = FrameworkRegistry.phpRunner(for: report), let binary = runner.kind.binary else {
            command = nil
            return
        }
        let builder = await session.commandBuilder(for: profile)
        command = (try? builder.tool(binary, []))?.commandLine
    }
}

private struct CheckRow: View {
    let check: ValidationCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DeckMetrics.spacingM) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 16)
                .accessibilityLabel(label)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title).font(.body.weight(.medium))
                Text(check.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .detailRow()
    }

    private var symbol: String {
        switch check.status {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .skipped: "minus.circle"
        }
    }

    private var color: Color {
        switch check.status {
        case .ok: .green
        case .warning: .orange
        case .error: .red
        case .skipped: .secondary
        }
    }

    private var label: String {
        switch check.status {
        case .ok: "OK"
        case .warning: "Warning"
        case .error: "Error"
        case .skipped: "Skipped"
        }
    }
}

// MARK: - Editor

/// Create / edit a profile. Fields depend on the kind. Parallelism is stored by the model but
/// edited once parallel runs are supported.
private struct ProfileEditorSheet: View {
    @State var profile: ExecutionProfile
    let session: ProjectSession
    @Environment(\.dismiss) private var dismiss
    @State private var installations: [PHPInstallation] = []
    @State private var versions: [String: String] = [:]
    @State private var environmentText = ""
    @State private var extraArgumentsText = ""
    @State private var composeFilesText = ""
    @State private var timeoutText = ""
    @State private var preText = ""
    @State private var postText = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(profile.id == nil ? "New Profile" : "Edit Profile")
                .font(.headline)
                .padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $profile.name)
                    Picker("Type", selection: $profile.kind) {
                        ForEach(ExecutionProfile.Kind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
                switch profile.kind {
                case .local: localSection
                case .dockerCompose, .sail: composeSection
                case .dockerContainer: containerSection
                }
                Section {
                    TextField("Environment variables", text: $environmentText, prompt: Text("KEY=value, one per line"), axis: .vertical)
                        .lineLimit(3...6)
                        .font(.body.monospaced())
                    TextField("Extra arguments", text: $extraArgumentsText, prompt: Text("one per line, e.g. --colors=never"), axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body.monospaced())
                    TextField("Timeout (seconds)", text: $timeoutText, prompt: Text("No limit"))
                    TextField("Before tests", text: $preText, prompt: Text("Shell commands, one per line"), axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body.monospaced())
                    TextField("After tests", text: $postText, prompt: Text("Shell commands, one per line"), axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body.monospaced())
                } header: {
                    Text("Run options")
                } footer: {
                    Text("Before / after commands run in the same environment (sh -c), and are shown in the console. If a \"before\" command fails, tests do not run; \"after\" commands run even when tests fail. Secrets (passwords, keys, tokens) are refused: keep them in .env.testing or in the container's environment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error {
                NoticeBanner(tone: .error, message: error)
                    .padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 560, height: 620)
        .onAppear(perform: load)
        .task { await loadInstallations() }
    }

    private var localSection: some View {
        Section("PHP") {
            Picker("PHP", selection: Binding(get: { profile.phpBinary ?? "" }, set: { profile.phpBinary = $0.isEmpty ? nil : $0 })) {
                Text("Choose…").tag("")
                ForEach(installations) { php in
                    Text("\(php.source)\(versions[php.path].map { " — \($0)" } ?? "")").tag(php.path)
                }
                if let current = profile.phpBinary, !installations.contains(where: { $0.path == current }) {
                    Text(current).tag(current)
                }
            }
            HStack {
                TextField("Path", text: Binding(get: { profile.phpBinary ?? "" }, set: { profile.phpBinary = $0.isEmpty ? nil : $0 }))
                    .font(.body.monospaced())
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/opt")
                    if panel.runModal() == .OK, let url = panel.url { profile.phpBinary = url.path }
                }
            }
            TextField("Working directory", text: Binding(get: { profile.workingDirectory ?? "" },
                                                         set: { profile.workingDirectory = $0.isEmpty ? nil : $0 }),
                      prompt: Text("Project root"))
        }
    }

    private var composeSection: some View {
        Section {
            let services = session.report?.docker.services ?? []
            if !services.isEmpty {
                Picker("Service", selection: Binding(get: { profile.service ?? "" }, set: { profile.service = $0 })) {
                    ForEach(services, id: \.self) { Text($0).tag($0) }
                    if let s = profile.service, !services.contains(s) { Text(s).tag(s) }
                }
            } else {
                TextField("Service", text: Binding(get: { profile.service ?? "" }, set: { profile.service = $0 }))
            }
            TextField("Compose files", text: $composeFilesText, prompt: Text("Default (compose.yaml / docker-compose.yml)"))
            containerFields
        } header: {
            Text(profile.kind == .sail ? "Laravel Sail" : "Docker Compose")
        } footer: {
            Text("Tests run with docker compose exec in a running service: start it first (sail up -d / docker compose up -d).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var containerSection: some View {
        Section("Container") {
            TextField("Container name or ID", text: Binding(get: { profile.container ?? "" }, set: { profile.container = $0 }))
            containerFields
        }
    }

    @ViewBuilder
    private var containerFields: some View {
        TextField("User", text: Binding(get: { profile.containerUser ?? "" }, set: { profile.containerUser = $0.isEmpty ? nil : $0 }),
                  prompt: Text("Container default"))
        TextField("Project path in container", text: Binding(get: { profile.containerPath ?? "" },
                                                             set: { profile.containerPath = $0.isEmpty ? nil : $0 }),
                  prompt: Text("/var/www/html"))
        TextField("PHP in container", text: Binding(get: { profile.phpBinary ?? "" }, set: { profile.phpBinary = $0.isEmpty ? nil : $0 }),
                  prompt: Text("php"))
    }

    private func load() {
        environmentText = profile.environment.keys.sorted().map { "\($0)=\(profile.environment[$0]!)" }.joined(separator: "\n")
        extraArgumentsText = profile.extraArguments.joined(separator: "\n")
        composeFilesText = profile.composeFiles.joined(separator: ", ")
        timeoutText = profile.timeoutSeconds.map(String.init) ?? ""
        preText = profile.preCommands.joined(separator: "\n")
        postText = profile.postCommands.joined(separator: "\n")
    }

    private func loadInstallations() async {
        installations = await session.phpInstallations()
        for php in installations {
            if let v = await PHPLocator.version(of: php.path) { versions[php.path] = v }
        }
    }

    private func save() {
        var p = profile
        var env: [String: String] = [:]
        for line in environmentText.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let key = parts.first, !key.isEmpty else { continue }
            env[key] = parts.count > 1 ? parts[1] : ""
        }
        p.environment = env
        p.extraArguments = extraArgumentsText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.preCommands = preText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.postCommands = postText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.composeFiles = composeFilesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let timeout = timeoutText.trimmingCharacters(in: .whitespaces)
        if timeout.isEmpty {
            p.timeoutSeconds = nil
        } else if let seconds = Int(timeout), seconds > 0 {
            p.timeoutSeconds = seconds
        } else {
            error = "Timeout must be a number of seconds."
            return
        }
        if p.kind == .local, p.phpBinary.map({ !FileManager.default.isExecutableFile(atPath: $0) }) ?? true {
            error = "Choose an executable PHP binary."
            return
        }
        do {
            try session.save(p)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
