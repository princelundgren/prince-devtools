import SwiftUI
import XCTest
@testable import PanelKit

final class HealthMetricsAndToolRowTests: XCTestCase {
    @MainActor
    func testHealthMetricsViewChunksTwoColumnsPerRowAndHandlesEdgeCounts() {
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

        let oneHeight = ImageRenderer(content: HealthMetricsView(items: Array(items.prefix(1))).frame(width: 288))
            .nsImage?.size.height ?? 0
        let twoHeight = ImageRenderer(content: HealthMetricsView(items: Array(items.prefix(2))).frame(width: 288))
            .nsImage?.size.height ?? 0
        let threeHeight = ImageRenderer(content: HealthMetricsView(items: Array(items.prefix(3))).frame(width: 288))
            .nsImage?.size.height ?? 0
        let fourHeight = ImageRenderer(content: HealthMetricsView(items: items).frame(width: 288))
            .nsImage?.size.height ?? 0
        XCTAssertGreaterThan(oneHeight, 0)
        XCTAssertEqual(twoHeight, oneHeight, accuracy: 1)
        XCTAssertGreaterThan(threeHeight, twoHeight)
        XCTAssertGreaterThan(fourHeight, twoHeight)

        // Empty item count renders cleanly without crashing.
        _ = ImageRenderer(content: HealthMetricsView(items: []).frame(width: 288)).nsImage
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
            title: "Logins",
            systemImage: "person.badge.key",
            tone: .yellow,
            value: "1 expiring",
            detail: "user@example.com",
            accessibilityLabel: "Logins: 1 expiring",
            action: CardAction(accessibilityHint: "Opens cloud logins", perform: {})
        )
        let redRow = ToolRowView(
            title: "Logins",
            systemImage: "person.badge.key",
            tone: .red,
            value: "1 expired",
            detail: "user@example.com",
            accessibilityLabel: "Logins: 1 expired",
            action: CardAction(accessibilityHint: "Opens cloud logins", perform: {})
        )

        XCTAssertFalse(infoRow.isAttention)
        XCTAssertEqual(infoRow.badgeSymbol, "network")
        XCTAssertTrue(yellowRow.isAttention)
        XCTAssertEqual(yellowRow.badgeSymbol, PanelTone.yellow.symbolName)
        XCTAssertTrue(redRow.isAttention)
        XCTAssertEqual(redRow.badgeSymbol, PanelTone.red.symbolName)

        XCTAssertNotNil(ImageRenderer(content: infoRow.frame(width: 288)).nsImage)
        XCTAssertNotNil(ImageRenderer(content: yellowRow.frame(width: 288)).nsImage)
        XCTAssertNotNil(ImageRenderer(content: redRow.frame(width: 288)).nsImage)
    }
}
