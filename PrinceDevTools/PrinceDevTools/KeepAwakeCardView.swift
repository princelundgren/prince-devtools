import KeepAwake
import PanelKit
import SwiftUI

/// Tactile control card for Keep Awake: a native macOS switch toggles On/Off directly, and the
/// card body opens Keep Awake timers and details. Any helper registration or approval action sits
/// inline at the bottom of the card.
struct KeepAwakeCardView: View {
    let keepAwake: KeepAwakeMonitor
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHeaderHovered = false
    @State private var isSubtitleHovered = false

    private var isDetailsHovered: Bool {
        isHeaderHovered || isSubtitleHovered
    }

    var body: some View {
        let card = KeepAwakeText.card(
            controller: keepAwake.controller,
            changeFailed: keepAwake.changeFailed,
            now: keepAwake.now,
            calendar: .autoupdatingCurrent,
            locale: .current)
        let tone = panelTone(card.tone)
        let isActive = keepAwake.isOn
        let isAttention = tone == .yellow || tone == .red
        let helperAction = keepAwakeInlineAction(keepAwake)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: keepAwake.showView) {
                    HStack(spacing: 8) {
                        Image(systemName: symbolName(tone: tone, isActive: isActive))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(iconColor(tone: tone, isActive: isActive, isAttention: isAttention))
                            .frame(width: 18, alignment: .center)

                        Text(KeepAwakeCard.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .onHover { isHeaderHovered = $0 }
                .help("Timers and Keep Awake details")
                .accessibilityHidden(true)

                Toggle(
                    isOn: Binding(
                        get: { keepAwake.isOn },
                        set: { newValue in
                            if newValue != keepAwake.isOn { keepAwake.toggle() }
                        }
                    )
                ) {
                    EmptyView()
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .help(card.toggleAccessibilityHint)
                .accessibilityLabel(card.accessibilityLabel)
                .accessibilityHint(card.toggleAccessibilityHint)
            }

            Button(action: keepAwake.showView) {
                HStack(spacing: 6) {
                    Text(subtitle(card: card))
                        .font(.caption)
                        .foregroundStyle(secondaryText(isTinted: isActive || isAttention))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isDetailsHovered ? .secondary : .tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isSubtitleHovered = $0 }
            .help("Timers and Keep Awake details")
            .accessibilityLabel("Keep Awake timers and details, \(subtitle(card: card))")
            .accessibilityHint("Opens Keep Awake timers and status")

            if let helperAction {
                Button(helperAction.title, action: helperAction.perform)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill(tone: tone, isActive: isActive, isAttention: isAttention), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor(tone: tone, isActive: isActive, isAttention: isAttention), lineWidth: 1)
        )
    }

    private func symbolName(tone: PanelTone, isActive: Bool) -> String {
        if tone == .yellow || tone == .red { return tone.symbolName }
        return isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
    }

    private func iconColor(tone: PanelTone, isActive: Bool, isAttention: Bool) -> Color {
        isActive || isAttention ? tone.color : .secondary
    }

    private func subtitle(card: KeepAwakeCard) -> String {
        card.detail ?? (keepAwake.isOn ? "Until turned off" : "Timers and schedule")
    }

    private func cardFill(tone: PanelTone, isActive: Bool, isAttention: Bool) -> AnyShapeStyle {
        if isAttention || isActive {
            return AnyShapeStyle(tone.color.opacity(isDetailsHovered ? 0.16 : 0.10))
        }
        return isDetailsHovered ? AnyShapeStyle(.quaternary.opacity(0.85)) : AnyShapeStyle(.quinary.opacity(0.85))
    }

    private func borderColor(tone: PanelTone, isActive: Bool, isAttention: Bool) -> Color {
        if isAttention || isActive {
            return tone.color.opacity(isDetailsHovered ? 0.36 : 0.22)
        }
        return Color.primary.opacity(isDetailsHovered ? (colorScheme == .dark ? 0.16 : 0.14) : (colorScheme == .dark ? 0.10 : 0.08))
    }

    private func secondaryText(isTinted: Bool) -> Color {
        colorScheme == .light && isTinted ? .primary : .secondary
    }
}
