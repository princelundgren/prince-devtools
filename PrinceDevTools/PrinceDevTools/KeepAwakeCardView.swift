import KeepAwake
import PanelKit
import SwiftUI

/// Control Center–style split module for Keep Awake: the circular coffee button on the left
/// toggles On/Off directly, and the sibling row on the right opens Keep Awake timers and details.
struct KeepAwakeRowView: View {
    let keepAwake: KeepAwakeMonitor
    @Environment(\.colorScheme) private var colorScheme
    @State private var isToggleHovered = false
    @State private var isDetailsHovered = false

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

        HStack(spacing: 0) {
            Button(action: keepAwake.toggle) {
                ZStack {
                    Circle()
                        .fill(circleFill(tone: tone, isActive: isActive))
                        .frame(width: 30, height: 30)
                    Image(systemName: circleSymbol(tone: tone, isActive: isActive))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isActive || isAttention ? .white : .primary)
                }
                .scaleEffect(isToggleHovered ? 1.06 : 1.0)
                .animation(.easeInOut(duration: 0.12), value: isToggleHovered)
                .padding(.leading, 9)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isToggleHovered = $0 }
            .help(card.toggleAccessibilityHint)
            .accessibilityLabel(card.accessibilityLabel)
            .accessibilityHint(card.toggleAccessibilityHint)

            Button(action: keepAwake.showView) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(KeepAwakeCard.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle(card: card))
                            .font(.caption)
                            .foregroundStyle(secondaryText(isTinted: isActive || isAttention))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(card.value)
                        .font(.subheadline.weight(isActive ? .medium : .regular))
                        .foregroundStyle(isActive || isAttention ? tone.color : .secondary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isDetailsHovered ? .secondary : .tertiary)
                }
                .padding(.leading, 2)
                .padding(.trailing, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isDetailsHovered = $0 }
            .help("Timers and Keep Awake details")
            .accessibilityLabel("Keep Awake timers and details")
            .accessibilityHint("Opens Keep Awake timers and status")
        }
        .background(rowFill(tone: tone, isActive: isActive, isAttention: isAttention), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor(tone: tone, isActive: isActive, isAttention: isAttention), lineWidth: 1)
        )
    }

    private func circleSymbol(tone: PanelTone, isActive: Bool) -> String {
        if tone == .yellow || tone == .red { return tone.symbolName }
        return isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
    }

    private func circleFill(tone: PanelTone, isActive: Bool) -> AnyShapeStyle {
        if tone == .yellow || tone == .red || isActive {
            return AnyShapeStyle(tone.color)
        }
        return isToggleHovered ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary)
    }

    private func subtitle(card: KeepAwakeCard) -> String {
        card.detail ?? (keepAwake.isOn ? "Until turned off" : "Click icon to keep awake")
    }

    private func rowFill(tone: PanelTone, isActive: Bool, isAttention: Bool) -> AnyShapeStyle {
        let hovered = isToggleHovered || isDetailsHovered
        if isAttention || isActive {
            return AnyShapeStyle(tone.color.opacity(hovered ? 0.18 : 0.12))
        }
        return hovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary)
    }

    private func borderColor(tone: PanelTone, isActive: Bool, isAttention: Bool) -> Color {
        let hovered = isToggleHovered || isDetailsHovered
        if isAttention || isActive {
            return tone.color.opacity(hovered ? 0.40 : 0.25)
        }
        return Color.primary.opacity(hovered ? (colorScheme == .dark ? 0.18 : 0.16) : (colorScheme == .dark ? 0.10 : 0.08))
    }

    private func secondaryText(isTinted: Bool) -> Color {
        colorScheme == .light && isTinted ? .primary : .secondary
    }
}
