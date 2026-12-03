import AppKit
import DeckDesign
import DeckProcess
import SwiftUI
import TestDeckKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Starts Sparkle: the scheduled update checks run from here.
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in _ = AppUpdater.shared }
    }

    /// No test process survives TestDeck (same rule as LaraDeck's quit cleanup).
    func applicationWillTerminate(_ notification: Notification) {
        // Test processes inside containers first (they need docker, which is still running).
        RemoteStops.shared.runAllSynchronously()
        ProcessRunner.terminateAllSynchronously()
    }
}

/// "Check for Updates…" in the app menu (disabled while a check is running).
private struct CheckForUpdatesButton: View {
    @State private var updater = AppUpdater.shared

    var body: some View {
        Button(tr("Check for Updates…")) { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

@main
struct TestDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Built once per process: SwiftUI may initialize the `App` struct more than once
    /// (same approach as LaraDeck).
    private static let sharedAppState = AppState()
    @State private var appState = TestDeckApp.sharedAppState

    var body: some Scene {
        WindowGroup("TestDeck", id: "main") {
            MainWindowView()
                .environment(appState)
                .appThemed()
                .environment(\.locale, appState.language.locale)
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            // Reading the language refreshes the menu items when it changes.
            let _ = appState.language
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton()
            }
            CommandGroup(replacing: .newItem) {
                Button(tr("Add Project…")) { appState.chooseAndAddProjects() }
                    .keyboardShortcut("o")
            }
            #if DEBUG
            CommandGroup(after: .windowList) {
                DesignGalleryMenuButton()
            }
            #endif
        }

        Settings {
            SettingsView()
                .id(appState.language)
                .environment(appState)
                .appThemed()
                .environment(\.locale, appState.language.locale)
        }

        #if DEBUG
        // Visual check of every DeckDesign component in the real app (Window › Design Gallery).
        Window("Design Gallery", id: DesignGalleryMenuButton.windowID) {
            DeckDesignGallery()
                .appThemed()
        }
        .defaultSize(width: 900, height: 900)
        #endif
    }
}

#if DEBUG
private struct DesignGalleryMenuButton: View {
    static let windowID = "design-gallery"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(tr("Design Gallery")) { openWindow(id: Self.windowID) }
            .keyboardShortcut("g", modifiers: [.command, .option, .shift])
    }
}
#endif
