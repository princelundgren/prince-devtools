import SwiftUI

/// A single grouped surface for drill-down monitor rows, with one subtle outer border and
/// hairline dividers between rows instead of per-row boxes.
public struct ToolGroupView<Content: View>: View {
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(.quinary.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var borderColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08)
    }
}

/// A hairline divider between rows inside ``ToolGroupView``.
public struct ToolGroupDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.10))
            .frame(height: 1)
    }
}

/// A compact uppercase section label for a panel group, with an optional trailing action.
public struct PanelSectionHeader<Trailing: View>: View {
    private let title: String
    private let trailing: Trailing

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(0.5)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
    }
}

public extension PanelSectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// A borderless interactive disclosure row for a drill-down monitor inside ``ToolGroupView``:
/// leading symbol, title and optional detail on the left, status value and disclosure chevron on
/// the right, with edge-to-edge hover highlight and pointing-hand cursor.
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
                Image(systemName: badgeSymbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconForeground)
                    .frame(width: 20, alignment: .center)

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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill)
            .contentShape(Rectangle())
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

    private var iconForeground: Color {
        isAttention ? tone.color : .secondary
    }

    private var valueColor: Color {
        isAttention ? tone.color : .secondary
    }

    private var rowFill: AnyShapeStyle {
        if isAttention {
            return AnyShapeStyle(tone.color.opacity(isHovered ? 0.16 : 0.10))
        }
        return isHovered ? AnyShapeStyle(.quaternary.opacity(0.75)) : AnyShapeStyle(.clear)
    }

    private var secondaryText: Color {
        colorScheme == .light && isAttention ? .primary : .secondary
    }
}
