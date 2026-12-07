import SwiftUI
import XCTest
@testable import PanelKit

final class MessageAreaAndFooterTests: XCTestCase {
    func testPanelFooterUpdateText() {
        XCTAssertEqual(
            panelFooterUpdateText(version: "1.2.3", isRelaunchPostponed: false),
            "Version 1.2.3 is ready")
        XCTAssertEqual(
            panelFooterUpdateText(version: "1.2.3", isRelaunchPostponed: true),
            "Version 1.2.3 installs after the logins finish")
    }

    @MainActor
    func testMessageAreaResolvesActivityMonitorBeforeExtraActions() {
        let withActivityMonitor = MessageArea(
            messages: [
                PanelMessage(id: "cpu", tone: .red, text: "CPU high", detail: nil, opensActivityMonitor: true),
                PanelMessage(id: "logins", tone: .yellow, text: "2 expiring", detail: nil, opensActivityMonitor: false),
            ],
            openActivityMonitor: {},
            extraActions: [PanelMessageAction(id: "due", title: "Log In to 2 Due", perform: {})]
        )
        XCTAssertEqual(withActivityMonitor.resolvedActionIDs, ["open-activity-monitor", "due"])

        let withoutActivityMonitor = MessageArea(
            messages: [
                PanelMessage(id: "logins", tone: .yellow, text: "2 expiring", detail: nil, opensActivityMonitor: false),
            ],
            openActivityMonitor: {},
            extraActions: [PanelMessageAction(id: "due", title: "Log In to 2 Due", perform: {})]
        )
        XCTAssertEqual(withoutActivityMonitor.resolvedActionIDs, ["due"])
    }

    @MainActor
    func testMessageAreaRendersYellowAndRedMessagesWithMultipleActions() {
        let messages = [
            PanelMessage(id: "cpu", tone: .red, text: "CPU avg 5 min is 91 %", detail: "swiftc", opensActivityMonitor: true),
            PanelMessage(id: "logins", tone: .yellow, text: "2 cloud logins expiring", detail: nil, opensActivityMonitor: false),
        ]
        let view = MessageArea(
            messages: messages,
            openActivityMonitor: {},
            extraActions: [PanelMessageAction(id: "due", title: "Log In to 2 Due", perform: {})]
        )
        .frame(width: 320)

        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.nsImage)
    }

    @MainActor
    func testPanelFooterRendersPostponedRelaunchState() {
        let view = PanelFooter(
            updateVersion: "1.2.3",
            isRelaunchPostponed: true,
            viewUpdate: {},
            openSettings: {},
            quit: {}
        )
        .frame(width: 320)

        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.nsImage)
    }
}
