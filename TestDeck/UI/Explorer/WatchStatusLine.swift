import DeckDesign
import SwiftUI
import TestDeckKit

/// Shown under the run bar while Watch Mode is on: what is watched, which tests run, and
/// what happened at the last save.
struct WatchStatusLine: View {
    let session: ProjectSession
    let onRunAll: () -> Void

    var body: some View {
        HStack(spacing: DeckMetrics.spacingM) {
            Image(systemName: "eye.fill")
                .foregroundStyle(DeckStyle.accent)
                .symbolEffect(.pulse, options: .repeating)
            Text(tr("Watching"))
                .font(.callout.weight(.semibold))
            Menu {
                Picker(tr("Run on save"), selection: Binding(get: { session.watchStrategy }, set: { session.watchStrategy = $0 })) {
                    ForEach(WatchStrategy.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                        Text(strategy.detail)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(session.watchStrategy.title)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(session.watchStrategy.detail)

            Divider().frame(height: 16)

            if let activity = session.watchActivity {
                Image(systemName: icon(activity.kind))
                    .foregroundStyle(color(activity.kind))
                Text(activity.message)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(activity.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Localization.locale)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if activity.kind == .affectsAll {
                    Button(tr("Run All"), action: onRunAll)
                        .buttonStyle(.deckOutline())
                        .controlSize(.small)
                        .disabled(session.isRunning)
                }
            } else {
                Text(tr("Save a file: the related tests run here."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                session.setWatching(false)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.deckIcon())
            .help(tr("Stop watching"))
        }
        .padding(.horizontal, DeckMetrics.spacingL)
        .padding(.vertical, DeckMetrics.spacingS)
        .background(DeckStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: DeckStyle.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DeckStyle.cardCornerRadius, style: .continuous)
                .strokeBorder(DeckStyle.accent.opacity(0.25))
        }
    }

    private func icon(_ kind: WatchActivity.Kind) -> String {
        switch kind {
        case .ran: "play.circle.fill"
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "minus.circle"
        case .affectsAll: "exclamationmark.circle.fill"
        case .queued: "clock.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func color(_ kind: WatchActivity.Kind) -> Color {
        switch kind {
        case .ran: DeckStyle.accent
        case .passed: .green
        case .failed: .red
        case .skipped: .secondary
        case .affectsAll, .queued: .orange
        case .error: .red
        }
    }
}
