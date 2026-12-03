import DeckDesign
import SwiftUI
import TestDeckKit

/// Sidebar: native `List` with collapsible sections and search, as in LaraDeck's `SidebarView`.
/// Sections: Favorites, user groups, then ungrouped projects. A favorite is listed only under
/// Favorites, so each project appears once.
struct SidebarView: View {
    @Binding var selection: Int64?
    @Environment(AppState.self) private var appState
    @State private var search = ""
    @State private var nameEdit: NameEditTarget?
    @State private var removing: Project?
    @AppStorage("sidebarCollapsedSections") private var collapsedStorage = ""

    var body: some View {
        let library = appState.library
        List(selection: $selection) {
            if library.projects.isEmpty {
                Section(tr("Projects")) {
                    Text(tr("No projects yet"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                let favorites = filtered(library.favorites)
                if !favorites.isEmpty {
                    section(tr("Favorites"), key: "favorites", projects: favorites)
                }
                ForEach(library.groups) { group in
                    section(group.name, key: "group-\(group.id ?? 0)", projects: filtered(library.projects(in: group).filter { !$0.isFavorite }), group: group)
                }
                let ungrouped = filtered(library.ungrouped.filter { !$0.isFavorite })
                if !ungrouped.isEmpty || library.groups.isEmpty {
                    section(library.groups.isEmpty ? tr("Projects") : tr("Ungrouped"), key: "ungrouped", projects: ungrouped)
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: tr("Search projects"))
        .toolbar {
            ToolbarItem {
                Menu {
                    Button(tr("Add Project…")) { appState.chooseAndAddProjects() }
                    Button(tr("New Group…")) { nameEdit = .newGroup(moving: nil) }
                } label: {
                    Label(tr("Add"), systemImage: "plus")
                }
                .help(tr("Add a project or a group"))
            }
        }
        .projectEditing(nameEdit: $nameEdit, removing: $removing, appState: appState)
    }

    @ViewBuilder
    private func section(_ title: String, key: String, projects: [Project], group: ProjectGroup? = nil) -> some View {
        Section(isExpanded: expansion(key)) {
            ForEach(projects) { project in
                ProjectRow(project: project)
                    // Non-optional tag: the selection is `Int64?` and SwiftUI wraps tags into an
                    // optional itself; an `Int64?` tag would become `Int64??` and never match,
                    // so clicking a project would select nothing. Saved projects always have an id.
                    .tag(project.id ?? -1)
                    .contextMenu {
                        ProjectContextMenu(project: project, nameEdit: $nameEdit, removing: $removing)
                    }
            }
            if projects.isEmpty {
                Text(search.isEmpty ? tr("Empty") : tr("No matches"))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        } header: {
            Text(title)
                .contextMenu {
                    if let group, let id = group.id {
                        Button(tr("Rename Group…")) { nameEdit = .renameGroup(group) }
                        Button(tr("Delete Group"), role: .destructive) {
                            appState.perform { try $0.deleteGroup(id) }
                        }
                    }
                }
        }
    }

    private func filtered(_ projects: [Project]) -> [Project] {
        projects.filter { $0.name.matchesFilter(search) || $0.path.matchesFilter(search) }
    }

    private func expansion(_ key: String) -> Binding<Bool> {
        Binding {
            !collapsedStorage.split(separator: ",").contains(Substring(key))
        } set: { expanded in
            var keys = Set(collapsedStorage.split(separator: ",").map(String.init))
            if expanded { keys.remove(key) } else { keys.insert(key) }
            collapsedStorage = keys.sorted().joined(separator: ",")
        }
    }
}

/// Sidebar row: avatar in the project's color (as in Snowflake Desktop), name, abbreviated
/// path; a warning when the folder no longer exists.
struct ProjectRow: View {
    @Environment(AppState.self) private var appState
    let project: Project

    var body: some View {
        HStack(spacing: 8) {
            ProjectAvatar(name: project.name, colorHex: project.colorHex, seed: project.path, size: 26)
                .opacity(project.folderExists ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text((project.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let id = project.id, let activity = appState.existingSession(id)?.activity {
                Spacer(minLength: 0)
                ProgressView()
                    .controlSize(.small)
                    .help(activity.summary)
            } else if let id = project.id, appState.watchingProjects.contains(id) {
                Spacer(minLength: 0)
                Image(systemName: "eye.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.pulse, options: .repeating)
                    .help(tr("Watch Mode is on"))
            }
            if !project.folderExists {
                Spacer(minLength: 0)
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(tr("Folder not found"))
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
