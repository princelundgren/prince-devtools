import SwiftUI
import XCTest
@testable import PanelKit

final class HealthMetricsAndToolRowTests: XCTestCase {
    @MainActor
    func testHealthMetricsViewRendersHorizontalStripAndOptionalNotes() {
        let items = [
            HealthMetricItem(
                title: "Memory", tone: .green, value: "Green", detail: "Swap 2.6 GB", gauge: nil,
                accessibilityLabel: "Memory: Green"),
            HealthMetricItem(
                title: "CPU", tone: .red, value: "92 %", detail: "node · 98 %", gauge: nil,
                accessibilityLabel: "CPU: 92 %"),
            HealthMetricItem(
                title: "Disk", tone: .green, value: "112 GB free", detail: nil, gauge: nil,
                accessibilityLabel: "Disk: 112 GB free"),
            HealthMetricItem(
                title: "Processes", tone: .green, value: "645/4 000", detail: nil, gauge: 0.16,
                accessibilityLabel: "Processes: 645 of 4 000"),
        ]

        let twoHeight = ImageRenderer(content: HealthMetricsView(items: Array(items.prefix(2))).frame(width: 488))
            .nsImage?.size.height ?? 0
        let threeHeight = ImageRenderer(content: HealthMetricsView(items: Array(items.prefix(3))).frame(width: 488))
            .nsImage?.size.height ?? 0
        let fourHeight = ImageRenderer(content: HealthMetricsView(items: items).frame(width: 488))
            .nsImage?.size.height ?? 0
        let withNoteHeight = ImageRenderer(
            content: HealthMetricsView(items: items, notes: ["Top of your processes: node 4.1 GB"]).frame(width: 488)
        ).nsImage?.size.height ?? 0

        XCTAssertGreaterThan(twoHeight, 0)
        XCTAssertEqual(threeHeight, twoHeight, accuracy: 1)
        XCTAssertLessThan(fourHeight, twoHeight * 1.5)
        XCTAssertGreaterThan(withNoteHeight, fourHeight)

        // Empty item count renders cleanly without crashing.
        _ = ImageRenderer(content: HealthMetricsView(items: []).frame(width: 488)).nsImage
    }

    @MainActor
    func testToolRowViewSwapsBadgeSymbolAndAttentionForWarningAndErrorTones() {
        let infoRow = ToolRowView(
            title: "Servers",
            systemImage: "network",
            tone: .info,
            value: "6 listening",
            detail: "6 orphaned",
            accessibilityLabel: "Servers: 6 listening",
            action: CardAction(accessibilityHint: "Opens the server list", perform: {})
        )
        let yellowRow = ToolRowView(
            title: "AI Usage",
            systemImage: "gauge.with.dots.needle.67percent",
            tone: .yellow,
            value: "85 % max",
            detail: "Provider · 5h",
            accessibilityLabel: "AI Usage: 85 % max",
            action: CardAction(accessibilityHint: "Opens AI usage", perform: {})
        )
        let redRow = ToolRowView(
            title: "AI Usage",
            systemImage: "gauge.with.dots.needle.67percent",
            tone: .red,
            value: "100 % max",
            detail: "Provider · Weekly",
            accessibilityLabel: "AI Usage: 100 % max",
            action: CardAction(accessibilityHint: "Opens AI usage", perform: {})
        )

        XCTAssertFalse(infoRow.isAttention)
        XCTAssertEqual(infoRow.badgeSymbol, "network")
        XCTAssertTrue(yellowRow.isAttention)
        XCTAssertEqual(yellowRow.badgeSymbol, PanelTone.yellow.symbolName)
        XCTAssertTrue(redRow.isAttention)
        XCTAssertEqual(redRow.badgeSymbol, PanelTone.red.symbolName)

        let grouped = VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader("MONITORS")
            ToolGroupView {
                infoRow
                ToolGroupDivider()
                yellowRow
                ToolGroupDivider()
                redRow
            }
        }
        .frame(width: 260)

        XCTAssertNotNil(ImageRenderer(content: grouped).nsImage)
    }
}
