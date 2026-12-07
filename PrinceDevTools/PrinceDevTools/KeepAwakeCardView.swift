import KeepAwake
import PanelKit
import SwiftUI

/// The Keep Awake card (slot 8, row 4 right): clicking the card toggles On/Off directly, and a
/// sibling button at the top-trailing corner opens the Keep Awake second view (timers & status).
struct KeepAwakeCardView: View {
    let keepAwake: KeepAwakeMonitor
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDetailsHovered = false

    var body: some View {
        let card = KeepAwakeText.card(
            controller: keepAwake.controller,
            changeFailed: keepAwake.changeFailed,
            now: keepAwake.now,
            calendar: .autoupdatingCurrent,
            locale: .current)
        let tone = panelTone(card.tone)

        ZStack(alignment: .topTrailing) {
            Button(action: keepAwake.toggle) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(KeepAwakeCard.title)
                        .font(.subheadline)
                        .foregroundStyle(secondaryText(for: tone))
                        .padding(.trailing, 24)
                    Label {
                        Text(card.value)
                            .font(.headline)
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: tone == .green ? "cup.and.saucer.fill" : tone.symbolName)
                            .foregroundStyle(tone.color)
                    }
                    if let detail = card.detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(secondaryText(for: tone))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
                .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.accessibilityLabel)
            .accessibilityHint(card.toggleAccessibilityHint)
            .accessibilityAddTraits(.isButton)

            Button(action: keepAwake.showView) {
                Image(systemName: "timer")
                    .font(.subheadline)
                    .foregroundStyle(isDetailsHovered ? .primary : secondaryText(for: tone))
                    .frame(width: 24, height: 24)
                    .background {
                        if isDetailsHovered {
                            RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isDetailsHovered = $0 }
            .padding(4)
            .help("Timers and Keep Awake details")
            .accessibilityLabel("Keep Awake timers and details")
            .accessibilityHint("Opens Keep Awake timers and status")
        }
        .background(tone.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func secondaryText(for tone: PanelTone) -> Color {
        colorScheme == .light && tone != .notKnown ? .primary : .secondary
    }
}
