import AppKit
import SwiftUI
import XCTest
@testable import Perch

/// Clicks the real buttons, in a window off screen.
final class ApprovalClickTests: XCTestCase {
    @MainActor
    func testTheSecondOfADoubleClickDoesntAnswerTheNextRequest() async throws {
        let app = AppModel(defaults: .forTest())
        for (agent, command) in [("x", "ls"), ("y", "rm -rf build")] {
            app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "agent_id": agent, "tool_name": "Bash", "tool_input": ["command": command]])
        }
        var pending: String? { app.agents.pendingApproval?.approval?.detail }

        let width: CGFloat = 480
        let session = try XCTUnwrap(app.agents.sessions.first)
        let height = NotchModel.List.sessionCardHeight(for: session, listWidth: width)
        let window = NSPanel(
            contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AgentSessionList().environment(app).environment(\.agentListWidth, width))
        window.orderFrontRegardless()
        defer { window.close() }

        // Allow, in the bottom right corner.
        let allow = NSPoint(x: width - NotchModel.List.rowInset - 30, y: 10 + NotchModel.List.approvalButtonsHeight / 2)
        func click() throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: allow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
        }

        try await Task.sleep(for: .milliseconds(100))
        try click()
        XCTAssertEqual(pending, "ls", "it only just came up")
        try await Task.sleep(for: .milliseconds(700))
        try click()
        XCTAssertEqual(pending, "rm -rf build")
        try await Task.sleep(for: .milliseconds(150))
        try click()
        XCTAssertEqual(pending, "rm -rf build", "nobody has read this one yet")
        try await Task.sleep(for: .milliseconds(700))
        try click()
        XCTAssertNil(pending)
    }
}
