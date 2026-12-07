import SwiftUI
import XCTest
@testable import PanelKit

final class HealthMetricsAndToolRowTests: XCTestCase {
    @MainActor
    func testHealthMetricsViewRendersFourMetrics() {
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
        let view = HealthMetricsView(items: items).frame(width: 288)
        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.nsImage)
    }

    @MainActor
    func testToolRowViewRendersInfoAndAttentionTones() {
        let infoRow = ToolRowView(
            title: "Servers",
            systemImage: "network",
            tone: .info,
            value: "6 listening",
            detail: "6 orphaned",
            accessibilityLabel: "Servers: 6 listening",
            action: CardAction(accessibilityHint: "Opens the server list", perform: {})
        )
        .frame(width: 288)

        let redRow = ToolRowView(
            title: "Logins",
            systemImage: "person.badge.key",
            tone: .red,
            value: "1 expired",
            detail: "user@example.com",
            accessibilityLabel: "Logins: 1 expired",
            action: CardAction(accessibilityHint: "Opens cloud logins", perform: {})
        )
        .frame(width: 288)

        XCTAssertNotNil(ImageRenderer(content: infoRow).nsImage)
        XCTAssertNotNil(ImageRenderer(content: redRow).nsImage)
    }
}
