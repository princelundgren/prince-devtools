import SwiftUI

/// A full-width interactive disclosure row for a drill-down tool (Servers, Containers, Logins):
/// leading icon/status badge, title and optional detail on the left, value and disclosure chevron
/// on the right, with hover highlight and pointing-hand cursor.
public struct ToolRowView: View {
    private let title: String
    private let systemImage: String
    private let tone: PanelTone
    private let value: String
    private let detail: String?
    private let accessibilityLabel: String
    private let action: CardAction

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    public init(
        title: String,
        systemImage: String,
        tone: PanelTone,
        value: String,
        detail: String?,
        accessibilityLabel: String,
        action: CardAction
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
        self.value = value
        self.detail = detail
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action.perform) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(badgeBackground)
                        .frame(width: 28, height: 28)
                    Image(systemName: badgeSymbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(badgeForeground)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .layoutPriority(1)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isHovered ? .secondary : .tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(action.accessibilityHint)
        .accessibilityAddTraits(.isButton)
    }

    var isAttention: Bool {
        tone == .yellow || tone == .red
    }

    var badgeSymbol: String {
        isAttention ? tone.symbolName : systemImage
    }

    private var badgeBackground: AnyShapeStyle {
        if isAttention {
            return AnyShapeStyle(tone.color.opacity(0.18))
        }
        return AnyShapeStyle(.quaternary)
    }

    private var badgeForeground: Color {
        isAttention ? tone.color : .primary
    }

    private var valueColor: Color {
        isAttention ? tone.color : .secondary
    }

    private var rowFill: AnyShapeStyle {
        if isAttention {
            return AnyShapeStyle(tone.color.opacity(isHovered ? 0.18 : 0.12))
        }
        return isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary)
    }

    private var borderColor: Color {
        if isAttention {
            return tone.color.opacity(isHovered ? 0.40 : 0.25)
        }
        return Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.18 : 0.16) : (colorScheme == .dark ? 0.10 : 0.08))
    }

    private var secondaryText: Color {
        colorScheme == .light && isAttention ? .primary : .secondary
    }
}
