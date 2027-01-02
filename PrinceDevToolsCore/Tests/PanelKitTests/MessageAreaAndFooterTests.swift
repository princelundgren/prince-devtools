import SwiftUI
import XCTest
@testable import PanelKit

final class MessageAreaAndFooterTests: XCTestCase {
    @MainActor
    private func renderedSize(_ view: some View, width: CGFloat? = nil) throws -> CGSize {
        let renderer = ImageRenderer(content: view)
        if let width {
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        }
        return try XCTUnwrap(renderer.nsImage).size
    }

    @MainActor
    private func renderRGBA8(_ view: some View, width: Int, height: Int) throws -> [UInt8] {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let renderer = ImageRenderer(
            content: view.frame(width: CGFloat(width), height: CGFloat(height), alignment: .topLeading))
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            renderer.render(rasterizationScale: 1) { _, draw in
                draw(context)
            }
        }
        return pixels
    }

    func testPanelFooterUpdateTextNamesWhatHoldsTheRelaunch() {
        XCTAssertEqual(
            panelFooterUpdateText(version: "1.2.3", relaunchHold: nil),
            "Version 1.2.3 is ready")
        XCTAssertEqual(
            panelFooterUpdateText(version: "1.2.3", relaunchHold: .loginBatch),
            "Version 1.2.3 installs after the logins finish")
        XCTAssertEqual(
            panelFooterUpdateText(version: "1.2.3", relaunchHold: .keepAwake),
            "Version 1.2.3 installs after Keep Awake is turned off")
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
    func testMessageAreaRendersYellowAndRedMessagesWithMultipleActions() throws {
        let cpuNoDetail = PanelMessage(
            id: "cpu", tone: .red, text: "CPU avg 5 min is 91 %", detail: nil, opensActivityMonitor: false)
        let cpuWithDetail = PanelMessage(
            id: "cpu", tone: .red, text: "CPU avg 5 min is 91 %", detail: "swiftc", opensActivityMonitor: false)
        let cpuWithAction = PanelMessage(
            id: "cpu", tone: .red, text: "CPU avg 5 min is 91 %", detail: "swiftc", opensActivityMonitor: true)
        let logins = PanelMessage(
            id: "logins", tone: .yellow, text: "2 cloud logins expiring", detail: nil, opensActivityMonitor: false)
        let extraAction = PanelMessageAction(id: "due", title: "Log In to 2 Due", perform: {})

        let emptyRenderer = ImageRenderer(
            content: MessageArea(messages: [], openActivityMonitor: {}, extraActions: [extraAction]))
        emptyRenderer.proposedSize = ProposedViewSize(width: 488, height: nil)
        let oneMessageHeight = try renderedSize(
            MessageArea(messages: [cpuNoDetail], openActivityMonitor: {}), width: 488
        ).height
        let withDetailHeight = try renderedSize(
            MessageArea(messages: [cpuWithDetail], openActivityMonitor: {}), width: 488
        ).height
        let twoMessagesHeight = try renderedSize(
            MessageArea(messages: [cpuWithDetail, logins], openActivityMonitor: {}), width: 488
        ).height
        let oneActionWideHeight = try renderedSize(
            MessageArea(messages: [cpuWithAction, logins], openActivityMonitor: {}), width: 488
        ).height
        let twoActionsWideHeight = try renderedSize(
            MessageArea(messages: [cpuWithAction, logins], openActivityMonitor: {}, extraActions: [extraAction]),
            width: 488
        ).height
        let oneActionNarrowHeight = try renderedSize(
            MessageArea(messages: [cpuWithAction, logins], openActivityMonitor: {}), width: 220
        ).height
        let twoActionsNarrowHeight = try renderedSize(
            MessageArea(messages: [cpuWithAction, logins], openActivityMonitor: {}, extraActions: [extraAction]),
            width: 220
        ).height

        var emptyHeight: CGFloat?
        emptyRenderer.render(rasterizationScale: 1) { size, _ in
            emptyHeight = size.height
        }
        XCTAssertEqual(try XCTUnwrap(emptyHeight), 0)
        XCTAssertGreaterThan(oneMessageHeight, 0)
        XCTAssertGreaterThan(withDetailHeight, oneMessageHeight)
        XCTAssertGreaterThan(twoMessagesHeight, withDetailHeight)
        XCTAssertGreaterThan(oneActionWideHeight, twoMessagesHeight)
        XCTAssertEqual(twoActionsWideHeight, oneActionWideHeight, accuracy: 1)
        XCTAssertGreaterThan(twoActionsNarrowHeight, oneActionNarrowHeight)
        XCTAssertGreaterThan(twoActionsNarrowHeight, twoActionsWideHeight)

        let yellowSameText = PanelMessage(
            id: "cpu", tone: .yellow, text: "CPU avg 5 min is 91 %", detail: nil, opensActivityMonitor: false)
        let toneHeight = max(1, Int(ceil(oneMessageHeight)))
        let redPixels = try renderRGBA8(
            MessageArea(messages: [cpuNoDetail], openActivityMonitor: {}), width: 488, height: toneHeight)
        let yellowPixels = try renderRGBA8(
            MessageArea(messages: [yellowSameText], openActivityMonitor: {}), width: 488, height: toneHeight)

        // ImageRenderer anti-aliasing can vary by 1 channel level across identical renders.
        let largestDifference = zip(redPixels, yellowPixels).map { abs(Int($0) - Int($1)) }.max()
        XCTAssertGreaterThan(largestDifference ?? 0, 1)
    }

    @MainActor
    func testPanelFooterRendersPostponedRelaunchState() throws {
        func footer(version: String?, relaunchHold: RelaunchHold? = nil) -> PanelFooter {
            PanelFooter(
                updateVersion: version,
                relaunchHold: relaunchHold,
                viewUpdate: {},
                openSettings: {},
                quit: {}
            )
        }

        let noUpdateWide = try renderedSize(footer(version: nil), width: 488)
        let readyWide = try renderedSize(footer(version: "1.2.3"), width: 488)
        let readyIdeal = try renderedSize(footer(version: "1.2.3"))

        XCTAssertGreaterThan(noUpdateWide.height, 0)
        XCTAssertGreaterThan(readyIdeal.width, 0)

        for hold in [RelaunchHold.loginBatch, .keepAwake] {
            let postponedWide = try renderedSize(footer(version: "1.2.3", relaunchHold: hold), width: 488)
            let postponedNarrow = try renderedSize(footer(version: "1.2.3", relaunchHold: hold), width: 220)
            let postponedIdeal = try renderedSize(footer(version: "1.2.3", relaunchHold: hold))

            XCTAssertGreaterThan(postponedWide.height, noUpdateWide.height)
            XCTAssertGreaterThan(readyWide.height, postponedWide.height)
            XCTAssertGreaterThan(postponedNarrow.height, postponedWide.height)
            XCTAssertGreaterThan(postponedIdeal.width, readyIdeal.width)
        }
    }
}
