import XCTest
@testable import PanelKit

final class MenuBarLabelTests: XCTestCase {
    private func message(_ text: String, tone: PanelTone = .red) -> PanelMessage {
        PanelMessage(id: text, tone: tone, text: text, detail: nil, opensActivityMonitor: false)
    }

    func testNoMessagesIsNormal() {
        let label = menuBarLabel(messages: [])

        XCTAssertFalse(label.isAttention)
        XCTAssertNil(label.attention)
        XCTAssertNil(label.symbolName)
        XCTAssertEqual(label.accessibilityLabel, "PrinceDevTools")
    }

    func testAnyRedMessageIsRedAttentionWithADifferentSymbol() {
        let normal = menuBarLabel(messages: [])
        let label = menuBarLabel(messages: [message("Memory pressure is red"), message("CPU avg 5 min is 91 %")])

        XCTAssertTrue(label.isAttention)
        XCTAssertEqual(label.attention, .red)
        XCTAssertNotEqual(label.symbolName, normal.symbolName)
        XCTAssertEqual(label.accessibilityLabel, "PrinceDevTools: Memory pressure is red")
    }

    func testOnlyYellowMessagesIsYellowAttention() {
        let label = menuBarLabel(messages: [message("prod expiring in 15m", tone: .yellow)])

        XCTAssertTrue(label.isAttention)
        XCTAssertEqual(label.attention, .yellow)
        XCTAssertEqual(label.accessibilityLabel, "PrinceDevTools: prod expiring in 15m")
    }

    func testMixedYellowAndRedMessagesIsRedAttention() {
        let label = menuBarLabel(messages: [
            message("prod expiring in 15m", tone: .yellow),
            message("Couldn't save cloud logins", tone: .red),
        ])

        XCTAssertEqual(label.attention, .red)
        XCTAssertEqual(label.accessibilityLabel, "PrinceDevTools: prod expiring in 15m")
    }

    func testTheAttentionSymbolExists() throws {
        let name = try XCTUnwrap(menuBarLabel(messages: [message("x")]).symbolName)

        XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil))
    }
}
