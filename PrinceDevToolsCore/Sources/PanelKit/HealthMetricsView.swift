import SwiftUI

/// One read-only metric cell inside `HealthMetricsView`.
public struct HealthMetricItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let tone: PanelTone
    public let value: String
    public let detail: String?
    public let gauge: Double?
    public let accessibilityLabel: String

    public init(
        title: String,
        tone: PanelTone,
        value: String,
        detail: String?,
        gauge: Double?,
        accessibilityLabel: String
    ) {
        self.id = title
        self.title = title
        self.tone = tone
        self.value = value
        self.detail = detail
        self.gauge = gauge
        self.accessibilityLabel = accessibilityLabel
    }
}

/// A clickable note under the strip's notes.
public struct HealthMetricLink {
    let text: String
    let action: CardAction

    /// `text` is shown as given, on at most two lines.
    public init(text: String, action: CardAction) {
        self.text = text
        self.action = action
    }
}

/// A quiet, recessed horizontal strip for System Health metrics, visually distinct from
/// interactive controls (no button chrome, no hover state, hairline internal dividers). Only its
/// link can be clicked.
/// Healthy metrics render in calm neutral typography so warning and critical states stand out.
public struct HealthMetricsView: View {
    private let items: [HealthMetricItem]
    private let notes: [String]
    private let link: HealthMetricLink?
    @Environment(\.colorScheme) private var colorScheme

    public init(items: [HealthMetricItem], notes: [String] = [], link: HealthMetricLink? = nil) {
        self.items = items
        self.notes = notes
        self.link = link
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !items.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(width: 1)
                        }
                        metricCell(item)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !notes.isEmpty || link != nil {
                if !items.isEmpty {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(height: 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        noteLine(note)
                            .accessibilityElement(children: .combine)
                    }
                    if let link {
                        Button(action: link.action.perform) {
                            HStack(spacing: 6) {
                                noteLine(link.text)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .accessibilityHint(link.action.accessibilityHint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(PanelTone.red.color.opacity(0.08))
            }
        }
        .background(.quinary.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func noteLine(_ note: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: PanelTone.red.symbolName)
                .font(.caption2)
                .foregroundStyle(PanelTone.red.color)
                .accessibilityHidden(true)
            Text(note)
                .font(.caption)
                .foregroundStyle(secondaryText(isAttention: true))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metricCell(_ item: HealthMetricItem) -> some View {
        let isAttention = item.tone == .red || item.tone == .yellow
        return VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.caption)
                .foregroundStyle(secondaryText(isAttention: isAttention))
            HStack(spacing: 4) {
                if isAttention {
                    Image(systemName: item.tone.symbolName)
                        .font(.caption)
                        .foregroundStyle(item.tone.color)
                }
                Text(item.value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isAttention ? item.tone.color : .primary)
                    .lineLimit(1)
            }
            if let detail = item.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(secondaryText(isAttention: isAttention))
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let gauge = item.gauge {
                ProgressView(value: min(max(gauge, 0), 1))
                    .tint(isAttention ? item.tone.color : .secondary)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isAttention ? item.tone.color.opacity(0.12) : .clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
    }

    private var dividerColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.10)
    }

    private func secondaryText(isAttention: Bool) -> Color {
        colorScheme == .light && isAttention ? .primary : .secondary
    }
}
