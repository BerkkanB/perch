import XCTest
@testable import Perch

/// The debug log must never hold anything personal, whatever an agent sends.
final class DebugLogTests: XCTestCase {
    private let secrets = [
        "fix the payroll export for Acme",       // a prompt
        "/Users/someone/work/acme-payroll",      // a folder
        "acme-payroll",                          // the project's name
        "rm -rf ~/Documents/taxes",               // a command
        "mcp__acme_internal_jira__create_issue", // an MCP server's name
        "acme_internal_jira",
        "Ship the payroll fix?",                 // a question
        "payroll-session-1234",                  // a session id
        "Payroll release",                       // a session's title
        "/Users/someone/work/acme-payroll/salaries.csv",
    ]

    @MainActor
    func testAgentEventsLogNothingPersonal() throws {
        var lines: [String] = []
        let log = DebugLog.shared
        let wasEnabled = log.isEnabled
        log.capture = { lines.append($0) }
        log.isEnabled = true
        defer {
            log.capture = nil
            log.isEnabled = wasEnabled
        }

        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        let id = "payroll-session-1234", cwd = "/Users/someone/work/acme-payroll"
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": id, "cwd": cwd, "prompt": "fix the payroll export for Acme"])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": id, "cwd": cwd, "tool_name": "Bash", "tool_input": ["command": "rm -rf ~/Documents/taxes"]])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "Read", "tool_input": ["file_path": "/Users/someone/work/acme-payroll/salaries.csv"]])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "mcp__acme_internal_jira__create_issue", "tool_input": [:]])
        center.simulate(["hook_event_name": "SubagentStart", "session_id": id, "agent_id": "agent-payroll", "agent_type": "Explore"])
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": id, "tool_name": "Bash", "tool_input": ["command": "rm -rf ~/Documents/taxes"]])
        center.decide("claude:\(id)", allow: false, reply: "fix the payroll export for Acme")
        center.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": [
            "recap": "Payroll release", "ask": "Ship the payroll fix?", "actions": [["label": "Yes"]],
        ]])
        center.simulate(["hook_event_name": "Stop", "session_id": id])
        center.simulate(["hook_event_name": "SessionEnd", "session_id": id])

        XCTAssertGreaterThan(lines.count, 5, "the events were logged")
        let all = lines.joined(separator: "\n")
        for secret in secrets {
            XCTAssertFalse(all.localizedCaseInsensitiveContains(secret), "logged \(secret)")
        }
        XCTAssertFalse(all.localizedCaseInsensitiveContains("acme"))
        XCTAssertFalse(all.localizedCaseInsensitiveContains("payroll"))
        XCTAssertTrue(all.contains("tool=mcp"), "an MCP tool shows only as mcp")
        XCTAssertTrue(all.contains("name=PermissionRequest"))
    }

    func testValuesKeepOnlyWhatTheySay() {
        XCTAssertEqual(LogValue.tool("mcp__acme_internal_jira__create_issue").text, "mcp")
        XCTAssertEqual(LogValue.tool("SomethingNew").text, "other")
        XCTAssertEqual(LogValue.tool("Bash").text, "Bash")
        XCTAssertEqual(LogValue.event("UserPromptSubmit").text, "UserPromptSubmit")
        XCTAssertEqual(LogValue.event("acme payroll").text, "other")
        XCTAssertEqual(LogValue.version("0.1.0 (acme)").text, "0.1.0")

        let tag = LogValue.tag("payroll-session-1234").text
        XCTAssertEqual(tag.count, 6)
        XCTAssertEqual(tag, LogValue.tag("payroll-session-1234").text, "the same session, the same tag")
        XCTAssertNotEqual(tag, LogValue.tag("payroll-session-1235").text)

        let error = NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [
            NSFilePathErrorKey: "/Users/someone/work/acme-payroll/settings.json",
            NSLocalizedDescriptionKey: "The file “settings.json” in acme-payroll couldn’t be opened.",
        ])
        XCTAssertEqual(LogValue.error(error).text, "NSCocoaErrorDomain#260")
        XCTAssertEqual(LogValue.state(AgentSession.State.waiting).text, "waiting")
    }

    @MainActor
    func testOffByDefault() throws {
        let defaults = UserDefaults.forTest()
        XCTAssertFalse(Preferences(defaults: defaults).debugLog)
    }
}
