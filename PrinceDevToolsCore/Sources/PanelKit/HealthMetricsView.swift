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

/// A quiet, recessed 2-column container for read-only System Health metrics, visually distinct
/// from interactive tool rows below it (no button chrome, no hover state, hairline internal dividers).
public struct HealthMetricsView: View {
    private let items: [HealthMetricItem]
    @Environment(\.colorScheme) private var colorScheme

    public init(items: [HealthMetricItem]) {
        self.items = items
    }

    public var body: some View {
        let rows = stride(from: 0, to: items.count, by: 2).map { index in
            Array(items[index..<min(index + 2, items.count)])
        }
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                if rowIndex > 0 {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(height: 1)
                }
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { colIndex, item in
                        if colIndex > 0 {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(width: 1)
                        }
                        metricCell(item)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(.quinary.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func metricCell(_ item: HealthMetricItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.caption)
                .foregroundStyle(secondaryText(for: item.tone))
            HStack(spacing: 5) {
                Image(systemName: item.tone.symbolName)
                    .font(.caption)
                    .foregroundStyle(item.tone.color)
                Text(item.value)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            if let detail = item.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(secondaryText(for: item.tone))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let gauge = item.gauge {
                ProgressView(value: min(max(gauge, 0), 1))
                    .tint(item.tone.color)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(item.tone == .red || item.tone == .yellow ? item.tone.color.opacity(0.12) : .clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
    }

    private var dividerColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.10)
    }

    private func secondaryText(for tone: PanelTone) -> Color {
        colorScheme == .light && (tone == .red || tone == .yellow) ? .primary : .secondary
    }
}
