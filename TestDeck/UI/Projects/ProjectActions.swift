import DeckDesign
import SwiftUI
import TestDeckKit

/// What the name sheet is editing.
enum NameEditTarget: Identifiable {
    case renameProject(Project)
    case newGroup(moving: Project?)
    case renameGroup(ProjectGroup)

    var id: String {
        switch self {
        case .renameProject(let p): "project-\(p.id ?? 0)"
        case .newGroup(let p): "new-group-\(p?.id ?? 0)"
        case .renameGroup(let g): "group-\(g.id ?? 0)"
        }
    }

    var title: String {
        switch self {
        case .renameProject: tr("Rename Project")
        case .newGroup: tr("New Group")
        case .renameGroup: tr("Rename Group")
        }
    }

    var initialName: String {
        switch self {
        case .renameProject(let p): p.name
        case .newGroup: ""
        case .renameGroup(let g): g.name
        }
    }

    @MainActor
    func commit(_ name: String, in appState: AppState) {
        appState.perform { store in
            switch self {
            case .renameProject(let p):
                if let id = p.id { try store.renameProject(id, to: name) }
            case .newGroup(let moving):
                let group = try store.createGroup(named: name)
                if let id = moving?.id { try store.move(id, toGroup: group.id) }
            case .renameGroup(let g):
                if let id = g.id { try store.renameGroup(id, to: name) }
            }
        }
    }
}

/// Small sheet with one text field (rename project, new / rename group).
struct NameSheet: View {
    let target: NameEditTarget
    let onCommit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(target.title).font(.headline)
            TextField(tr("Name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(tr("Save"), action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = target.initialName }
    }

    private func commit() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onCommit(name)
        dismiss()
    }
}

/// Context menu shared by sidebar rows and the project header.
struct ProjectContextMenu: View {
    let project: Project
    @Binding var nameEdit: NameEditTarget?
    @Binding var removing: Project?
    @Environment(AppState.self) private var appState

    private func setColor(_ hex: String?) {
        guard let id = project.id else { return }
        appState.perform { try $0.setColor(id, hex) }
    }

    var body: some View {
        Button(tr("Show in Finder")) { ExternalApps.revealInFinder(project.url) }
        if let terminal = ExternalApps.preferredTerminal {
            Button(tr("Open in {1}", "\(terminal.name)")) { open(with: terminal) }
        }
        if let editor = ExternalApps.preferredEditor {
            Button(tr("Open in {1}", "\(editor.name)")) { open(with: editor) }
        }
        Divider()
        Button(project.isFavorite ? tr("Remove from Favorites") : tr("Add to Favorites")) {
            guard let id = project.id else { return }
            appState.perform { try $0.setFavorite(id, !project.isFavorite) }
        }
        Menu(tr("Move to Group")) {
            Button(tr("No Group")) { move(to: nil) }
                .disabled(project.groupId == nil)
            if !appState.library.groups.isEmpty { Divider() }
            ForEach(appState.library.groups) { group in
                Button(group.name) { move(to: group.id) }
                    .disabled(project.groupId == group.id)
            }
            Divider()
            Button(tr("New Group…")) { nameEdit = .newGroup(moving: project) }
        }
        Button(tr("Rename…")) { nameEdit = .renameProject(project) }
        Menu(tr("Color")) {
            ForEach(ProjectAvatar.presets, id: \.hex) { preset in
                Button {
                    setColor(preset.hex)
                } label: {
                    Label { Text(preset.name) } icon: { Image(nsImage: ProjectAvatar.swatch(preset.hex)) }
                }
                .disabled(project.colorHex?.uppercased() == preset.hex)
            }
            Divider()
            Button(tr("Automatic")) { setColor(nil) }
                .disabled(project.colorHex == nil)
        }
        Divider()
        Button(tr("Remove from TestDeck…"), role: .destructive) { removing = project }
    }

    private func move(to groupId: Int64?) {
        guard let id = project.id else { return }
        appState.perform { try $0.move(id, toGroup: groupId) }
    }

    private func open(with app: ExternalApp) {
        Task {
            do { try await ExternalApps.open(project.url, with: app) }
            catch { appState.show(.error, tr("Could not open {1}: {2}", "\(app.name)", "\(error.localizedDescription)")) }
        }
    }
}

extension View {
    /// Rename / new group sheet and "remove project" confirmation, attached once per screen.
    func projectEditing(nameEdit: Binding<NameEditTarget?>, removing: Binding<Project?>, appState: AppState) -> some View {
        sheet(item: nameEdit) { target in
            NameSheet(target: target) { target.commit($0, in: appState) }
        }
        .confirmationDialog(
            tr("Remove “{1}” from TestDeck?", "\(removing.wrappedValue?.name ?? "")"),
            isPresented: Binding(get: { removing.wrappedValue != nil }, set: { if !$0 { removing.wrappedValue = nil } }),
            presenting: removing.wrappedValue
        ) { project in
            Button(tr("Remove"), role: .destructive) {
                guard let id = project.id else { return }
                appState.perform { try $0.removeProject(id) }
            }
        } message: { _ in
            Text(tr("The project folder and its files are not touched."))
        }
    }
}
