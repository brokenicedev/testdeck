import DeckDesign
import SwiftUI

/// The project's pages as glass pill tabs, inside the page (not the window toolbar, where macOS
/// re-centers items when an inspector opens). Each section keeps its own ⌘ number even when
/// another one is hidden (a section a project has no content for).
struct SectionTabs: View {
    @Binding var selection: ProjectSection
    var hidden: Set<ProjectSection> = []
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(ProjectSection.allCases.enumerated()).filter { !hidden.contains($0.element) }, id: \.element) { index, section in
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = section }
                } label: {
                    Label(section.title, systemImage: section.symbol)
                        .font(.callout.weight(selection == section ? .semibold : .regular))
                        .foregroundStyle(selection == section ? DeckStyle.accent : Color.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            if selection == section {
                                Capsule()
                                    .fill(DeckStyle.accent.opacity(0.15))
                                    .overlay(Capsule().strokeBorder(DeckStyle.accent.opacity(0.35), lineWidth: 1))
                                    .matchedGeometryEffect(id: "tab", in: highlight)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help("\(section.title) (⌘\(index + 1))")
                .accessibilityAddTraits(selection == section ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DeckStyle.cardBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckStyle.cardBorder, lineWidth: 1))
        .fixedSize()
    }
}
