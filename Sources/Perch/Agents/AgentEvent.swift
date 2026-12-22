import Foundation

/// Something that happened in an agent's session, in Perch's own terms. Each kind of agent has one
/// place that translates its events into these (see `ClaudeEvent`); everything after that is the
/// same for all of them.
struct AgentEvent {
    struct ToolCall {
        var name: String
        var input: [String: Any]
    }

    enum Kind {
        /// Starts with nothing going. A resumed session still has the question it ended with.
        case sessionStarted(isResumed: Bool)
        /// Carries on where it was: its context was compacted.
        case sessionCompacted
        case sessionEnded
        /// Your message, or nil for one the agent's own program sent.
        case prompted(String?)
        case toolStarted(ToolCall)
        case toolEnded(ToolCall)
        /// It needs your permission, or answers, to go on.
        case asked(PendingApproval)
        /// Its own program says a prompt is open there, not whose.
        case promptOpened
        /// Its own program says nothing goes on and it's your turn.
        case wentQuiet
        case subagentStarted
        case subagentStopped
        /// `tasks` is the event that may list what outlives the turn.
        case turnEnded(tasks: [String: Any])
        case turnFailed
        case other
    }

    var sessionID: String
    var agent: AgentKind
    var kind: Kind
    /// The subagent it's about or from; nil for the main conversation.
    var agentID: String?
    var agentType: String?
    var cwd: String?
    var terminal: TerminalInfo?
    var processID: Int32?
}

/// Claude Code's hook events.
enum ClaudeEvent {
    static func sessionID(_ rawID: String) -> String { "claude:\(rawID)" }

    /// Nil when it isn't one.
    static func read(_ payload: [String: Any], environment: [String: String] = [:]) -> AgentEvent? {
        guard let name = payload["hook_event_name"] as? String, let rawID = payload["session_id"] as? String else { return nil }
        func text(_ key: String) -> String? { (payload[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let agentID = text("agent_id")
        let call = AgentEvent.ToolCall(name: text("tool_name") ?? "Tool", input: payload["tool_input"] as? [String: Any] ?? [:])

        let kind: AgentEvent.Kind = switch name {
        case "SessionStart":
            text("source") == "compact" ? .sessionCompacted : .sessionStarted(isResumed: text("source") == "resume")
        case "SessionEnd": .sessionEnded
        case "UserPromptSubmit":
            // What Claude Code sends by itself, such as "<task-notification>" when background work
            // ends, isn't your prompt.
            .prompted(text("prompt").flatMap { TranscriptTail.isFromClaudeCode($0) ? nil : $0 })
        case "PreToolUse": .toolStarted(call)
        case "PostToolUse", "PostToolUseFailure": .toolEnded(call)
        case "PermissionRequest": .asked(PendingApproval(tool: call.name, input: call.input, agentID: agentID))
        case "Notification":
            switch text("notification_type") {
            case "permission_prompt": .promptOpened
            case "idle_prompt": .wentQuiet
            default: .other
            }
        case "SubagentStart": .subagentStarted
        case "SubagentStop": .subagentStopped
        case "Stop": .turnEnded(tasks: payload)
        case "StopFailure": .turnFailed
        default: .other
        }
        return AgentEvent(
            sessionID: sessionID(rawID), agent: .claude, kind: kind, agentID: agentID, agentType: text("agent_type"),
            cwd: text("cwd"), terminal: environment.isEmpty ? nil : TerminalInfo(environment: environment),
            processID: environment["agent_pid"].flatMap(Int32.init)
        )
    }
}
