import DeckDesign
import SwiftUI
import TestDeckKit

/// Rename, recolor and delete the project's tags. Tags are added from the Test Explorer's
/// context menu (Tags › New Tag…).
struct TagManagerSheet: View {
    let session: ProjectSession
    /// The whole tree, to count the tests of each tag and spot nodes that no longer exist.
    let tree: [TestTreeNode]
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var deleting: TestTag?

    var body: some View {
        VStack(alignment: .leading, spacing: DeckMetrics.spacingM) {
            Text(tr("Tags")).font(.title2.weight(.semibold))
            Text(tr("A tag groups PHP, JavaScript and E2E tests. On a folder or a file it also covers the tests added later."))
                .font(.callout)
                .foregroundStyle(.secondary)
            List {
                ForEach(session.tags) { tagged in
                    TagRow(tagged: tagged, tree: tree, onSave: save, onDelete: { deleting = tagged.tag })
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button(tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(DeckMetrics.spacingL)
        .frame(width: 520)
        .confirmationDialog(tr("Delete the tag “{1}”?", deleting?.name ?? ""), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(tr("Delete"), role: .destructive) {
                if let tag = deleting {
                    do { try session.deleteTag(tag) } catch { appState.show(.error, error.localizedDescription) }
                }
                deleting = nil
            }
        } message: {
            Text(tr("Only the tag is deleted: the tests are not touched."))
        }
    }

    private func save(_ tag: TestTag) {
        do { try session.saveTag(tag) } catch { appState.show(.error, error.localizedDescription) }
    }
}

private struct TagRow: View {
    let tagged: TaggedNodes
    let tree: [TestTreeNode]
    let onSave: (TestTag) -> Void
    let onDelete: () -> Void
    @State private var name = ""

    var body: some View {
        HStack(spacing: DeckMetrics.spacingS) {
            Menu {
                ForEach(TestTag.palette, id: \.self) { hex in
                    Button {
                        var tag = tagged.tag
                        tag.colorHex = hex
                        onSave(tag)
                    } label: {
                        Label { Text(hex) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(hex: hex)) }
                    }
                }
            } label: {
                Image(systemName: "tag.fill").foregroundStyle(Color(hex: tagged.tag.colorHex))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help(tr("Color"))
            TextField(tr("Name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(rename)
                .frame(maxWidth: 200)
            VStack(alignment: .leading, spacing: 1) {
                Text(trCount(testCount, one: "{1} test", other: "{1} tests"))
                    .font(.callout.monospacedDigit())
                if missing > 0 {
                    Text(trCount(missing, one: "{1} item no longer exists", other: "{1} items no longer exist"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help(tr("Renamed or deleted files and folders: the tag no longer covers them."))
                }
            }
            Spacer()
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.deckIcon(accent: .red))
                .help(tr("Delete Tag…"))
        }
        .onAppear { name = tagged.tag.name }
        .onChange(of: tagged.tag.name) { _, new in name = new }
    }

    private var testCount: Int {
        TestTagging.roots(tree, members: tagged.nodeIds).reduce(0) { $0 + $1.testCount }
    }

    private var missing: Int {
        TestTagging.missing(tagged.nodeIds, in: tree).count
    }

    private func rename() {
        guard name != tagged.tag.name else { return }
        var tag = tagged.tag
        tag.name = name
        onSave(tag)
    }
}
