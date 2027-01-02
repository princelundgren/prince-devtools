import SwiftUI
import XCTest
@testable import PanelKit

final class ToolRowAccessibilityTests: XCTestCase {
    @MainActor
    func testAccessibilityPressRunsTheRowAction() throws {
        var pressCount = 0
        let row = ToolRowView(
            title: "Servers",
            systemImage: "network",
            tone: .info,
            value: "6 listening",
            detail: "6 orphaned",
            accessibilityLabel: "Servers: 6 listening",
            action: CardAction(accessibilityHint: "Opens the server list", perform: { pressCount += 1 }))
        let host = NSHostingView(rootView: row.frame(width: 260))
        // SwiftUI builds its accessibility nodes only once an assistive client asks for them.
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        runMainLoop { accessibilityButton(under: host) != nil }
        let button = try XCTUnwrap(accessibilityButton(under: host))
        XCTAssertEqual(button.value(forKey: "accessibilityLabel") as? String, "Servers: 6 listening")
        XCTAssertEqual(button.value(forKey: "accessibilityHelp") as? String, "Opens the server list")
        XCTAssertEqual((button as AnyObject).accessibilityPerformPress?(), true)
        runMainLoop { pressCount > 0 }
        XCTAssertEqual(pressCount, 1)
    }

    @MainActor
    private func runMainLoop(until isDone: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !isDone(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    // SwiftUI's nodes answer the accessibility methods without declaring `NSAccessibilityProtocol`.
    @MainActor
    private func accessibilityButton(under element: NSObject) -> NSObject? {
        if element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue {
            return element
        }
        let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
        return children.lazy.compactMap { self.accessibilityButton(under: $0) }.first
    }
}
