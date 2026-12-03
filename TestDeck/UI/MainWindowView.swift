import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Main window: native split view as in LaraDeck (`laradeck/UI/MainWindowView.swift`).
/// The inspector and the bottom console are added when the features that fill them exist.
struct MainWindowView: View {
    @Environment(AppState.self) private var appState
    /// Selected project, restored per window.
    @SceneStorage("selectedProjectID") private var storedSelection: Int?
    @State private var selection: Int64?
    @SceneStorage("projectSection") private var section: ProjectSection = .overview
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            // A new language rebuilds the columns with the new strings (the selection stays).
            SidebarView(selection: $selection)
                .id(appState.language)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
                .scrollContentBackground(.hidden)
                .background(DeckStyle.current.glass ? Color.clear : DeckStyle.current.header)
                .themedToolbar()
        } detail: {
            detail
                .id(appState.language)
                .toolbar {
                    if !appState.activeRuns.isEmpty {
                        ToolbarItem(placement: .automatic) {
                            RunActivityToolbarItem { id in
                                selection = id
                                section = .tests
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { banners }
                .background { ThemeBackground(tint: selectedProject?.colorHex.map { Color(hex: $0) }) }
                .themedToolbar()
        }
        .frame(minWidth: 900, minHeight: 560)
        .dropDestination(for: URL.self) { urls, _ in
            appState.addProjects(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DeckStyle.accent, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { selection = storedSelection.map(Int64.init) }
        .onChange(of: selection) { _, new in
            storedSelection = new.map(Int.init)
            if let project = appState.library.project(id: new) { appState.markOpened(project) }
        }
        .onChange(of: appState.lastAddedProjectID) { _, new in
            if let new { selection = new }
        }
        // Pick up file changes made in the editor when coming back to TestDeck
        // (automatic file watching arrives with Watch Mode).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard let project = selectedProject else { return }
            Task { await appState.session(for: project).refresh(ifOlderThan: 3) }
        }
    }

    private var selectedProject: Project? {
        appState.library.project(id: selection)
    }

    @ViewBuilder
    private var detail: some View {
        if let project = selectedProject {
            ProjectDetailView(project: project, section: $section)
                .id(project.id)
                .toolbar {
                    // As in LaraDeck: back to the welcome screen (the project stays in the sidebar).
                    ToolbarItem(placement: .navigation) {
                        Button {
                            selection = nil
                        } label: {
                            Label(tr("Close"), systemImage: "xmark")
                        }
                        .keyboardShortcut("w", modifiers: [.command, .shift])
                        .help(tr("Close project (⇧⌘W)"))
                    }
                    ToolbarItem(placement: .automatic) {
                        ProfileToolbarPicker(session: appState.session(for: project))
                    }
                }
        } else {
            WelcomeView()
        }
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: DeckMetrics.spacingS) {
            if let error = appState.startupError {
                NoticeBanner(tone: .error, message: error)
            }
            if let notice = appState.notice {
                NoticeBanner(tone: notice.tone, message: notice.message) { appState.dismissNotice() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.top, appState.startupError != nil || appState.notice != nil ? DeckMetrics.spacingL : 0)
        .animation(.easeInOut(duration: 0.2), value: appState.notice)
    }
}

/// Toolbar menu with the project's execution profiles; choosing one makes it the default.
private struct ProfileToolbarPicker: View {
    let session: ProjectSession
    @Environment(AppState.self) private var appState

    var body: some View {
        if let current = session.defaultProfile {
            Menu {
                ForEach(session.profiles) { profile in
                    Button {
                        do { try session.makeDefault(profile) } catch { appState.show(.error, error.localizedDescription) }
                    } label: {
                        if profile.isDefault {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
            } label: {
                Label(current.name, systemImage: current.kind.usesDocker ? "shippingbox" : "terminal")
                    .labelStyle(.titleAndIcon)
            }
            .help(tr("Execution profile used to run tests"))
        }
    }
}

/// Toolbar: what is running, in any project (spinner, project, run, progress). A click opens
/// the project's tests; with more projects running, a menu lists them.
private struct RunActivityToolbarItem: View {
    let open: (Int64) -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        let active = appState.activeRuns
        if active.count == 1, let only = active.first {
            Button {
                if let id = only.project.id { open(id) }
            } label: {
                label(only.project.name + " · " + only.activity.summary)
            }
            .help(tr("{1}: {2}. Click to open its tests.", "\(only.project.name)", "\(only.activity.summary)"))
        } else {
            Menu {
                ForEach(active, id: \.project.id) { item in
                    Button(item.project.name + " · " + item.activity.summary) {
                        if let id = item.project.id { open(id) }
                    }
                }
            } label: {
                label(tr("{1} projects running", "\(active.count)"))
            }
        }
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 360, alignment: .leading)
        }
    }
}
