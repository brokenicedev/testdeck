import AppKit
import DeckDesign
import SwiftUI
import TestDeckKit

/// Empty detail area, with the same hero layout and dashed frame as LaraDeck's
/// `MainWindowView.emptyDetailView`.
struct WelcomeView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 28) {
                // The app icon, as LaraDeck's empty state does.
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 128, height: 128)
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
                    .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text(tr("Run every test."))
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(tr("Ship with confidence."))
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                Text(tr("TestDeck discovers, runs and tracks the tests of your Laravel, PHP and JavaScript projects, without leaving a native Mac app."))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .frame(maxWidth: 420)

                HStack(spacing: 12) {
                    Button {
                        appState.chooseAndAddProjects()
                    } label: {
                        Label(tr("Add Project"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Label(tr("or drag a folder here"), systemImage: "folder.badge.plus")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 48)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(.quaternary)
                .padding(32)
        }
    }
}

#Preview {
    WelcomeView()
        .environment(AppState(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("TestDeckPreview"))))
        .frame(width: 800, height: 600)
}
