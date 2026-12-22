import AppKit
import Foundation

/// One coding agent session, built up from its events. SessionState.swift says how they change it.
struct AgentSession: Identifiable, Equatable {
    /// `source:session_id`, e.g. `claude:1f3a…`.
    let id: String
    let agent: AgentKind
    var cwd: String
    var lastPrompt: String?
    /// What it is doing right now, e.g. "Writing middleware.ts".
    var activity: String?
    /// The same, shortened for beside the notch: a symbol and the file or command.
    var glance: AgentGlance?
    var turn = Turn.none {
        didSet { if turn != .finished { untoldFinish = nil } }
    }
    /// When its turn ended, until "Done" has been said for it. Nil once nobody needs to be told.
    var untoldFinish: Date?
    /// Everyone in it who waits for your answer, the first to ask first.
    var requests: [Request] = []
    var startedAt = Date.now
    var updatedAt = Date.now
    /// Where it goes in the list: its last event, taken at most every 10 s while nothing changes,
    /// so a busy session doesn't jump to the top at every tool call.
    var orderedAt = Date.now
    /// When you sent the prompt it's working on, for "Done 4m".
    var turnStartedAt: Date?
    var terminal: TerminalInfo?
    /// Its task list for this turn, if it keeps one.
    var plan: AgentPlan?
    var background = BackgroundWork()
    /// The agent's own process, to look for its background shells under.
    var processID: Int32?
    /// The session's name in Claude Code.
    var title: String?

    var project: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? agent.displayName : name
    }

    /// The question its last turn ended with, until your next message.
    var question: TurnQuestion?
    /// The session in the Claude app, to open it there.
    var appSessionID: String?

    /// One at work and one that asks, for the notch to show while you choose how it looks.
    static let samples = [
        AgentSession(id: "sample:web-app", agent: .claude, cwd: "/web-app", glance: AgentGlance(symbol: "pencil", text: "login.swift"), turn: .running, startedAt: .distantPast),
        AgentSession(id: "sample:backend", agent: .claude, cwd: "/backend", turn: .running, requests: [Request(approval: nil, place: .app)], startedAt: .distantPast + 60),
    ]

    /// The question it ended its turn with, when that's what it waits with.
    var openQuestion: TurnQuestion? {
        state == .waiting && requests.isEmpty ? question : nil
    }

    var badgeGlance: AgentGlance { badgeGlance(as: state) }

    /// What the collapsed notch shows for this session in `state`.
    func badgeGlance(as state: State) -> AgentGlance {
        switch state {
        case .background: AgentGlance(symbol: background.agents.isEmpty ? "terminal" : "person.2", text: background.counts ?? "working")
        case .waiting where openQuestion != nil:
            AgentGlance(symbol: "questionmark.bubble.fill", text: openQuestion?.question ?? "asks you")
        case .waiting where asked?.questions.isEmpty == false: AgentGlance(symbol: "questionmark.bubble.fill", text: "asks you")
        case .waiting: AgentGlance(symbol: "hand.raised.fill", text: "needs you")
        case .done: AgentGlance(symbol: "checkmark", text: "done")
        case .idle: AgentGlance(symbol: "pause.fill", text: "idle")
        case .working: glance ?? AgentGlance(symbol: nil, text: "working")
        }
    }

    /// The line under the prompt: what it's doing, or its state.
    var statusText: String { statusText(as: state) }

    func statusText(as state: State) -> String {
        switch state {
        case .background: background.summary ?? "Working in the background"
        case .waiting where openQuestion != nil: "Finished, with a question for you"
        case .waiting:
            if let asked {
                switch asked.questions.count {
                case 0: "Needs approval · \(asked.tool)"
                case 1: "Has a question for you"
                default: "Has \(asked.questions.count) questions for you"
                }
            } else {
                "Needs your approval"
            }
        case .working:
            [activity ?? "Working…", background.counts].compactMap { $0 }.joined(separator: " · ")
        case .done: "Done"
        case .idle: "Waiting for your prompt"
        }
    }
}

enum AgentKind: String, Equatable {
    case claude

    var displayName: String {
        switch self {
        case .claude: "Claude"
        }
    }
}

/// A very short "what": a symbol and a file name, command or word. No symbol for thinking:
/// the dot grid beside it already says it's busy.
struct AgentGlance: Equatable {
    var symbol: String?
    var text: String
}

/// A tool call waiting for Allow or Deny, or Claude's questions waiting for answers.
struct PendingApproval: Equatable {
    let id = UUID()
    var tool: String
    /// The command, file, URL or plan it wants to use, in full.
    var detail: String
    /// What it says the command is for, when it says.
    var summary: String?
    /// Claude's multiple-choice questions, when the tool is AskUserQuestion.
    var questions: [AgentQuestion]
    /// The subagent asking; nil for the main conversation.
    var agentID: String?
    /// Your answers so far. They stay when the notch closes before you're done.
    var draft = QuestionDraft()
    /// You said "Later": it waits in the list, without opening the notch.
    var isPutOff = false

    init(tool: String, input: [String: Any], agentID: String? = nil) {
        self.tool = tool
        self.agentID = agentID
        questions = tool == "AskUserQuestion" ? AgentQuestion.questions(in: input) : []
        detail = questions.isEmpty ? ToolDescription.detail(tool: tool, input: input) : ""
        summary = (input["description"] as? String).flatMap { $0.isEmpty ? nil : ToolDescription.firstLine($0, limit: 120) }
    }
}

/// One of Claude's multiple-choice questions (the AskUserQuestion tool).
struct AgentQuestion: Equatable {
    struct Option: Equatable {
        var label: String
        var description: String
    }

    /// The full question; its answer goes back under this text.
    var question: String
    /// A short label, e.g. "Version".
    var header: String
    var options: [Option]
    var multiSelect: Bool

    /// The questions in an AskUserQuestion input.
    static func questions(in input: [String: Any]) -> [AgentQuestion] {
        guard let items = input["questions"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let question = item["question"] as? String, !question.isEmpty else { return nil }
            let options = (item["options"] as? [[String: Any]] ?? []).compactMap { option -> Option? in
                guard let label = option["label"] as? String, !label.isEmpty else { return nil }
                return Option(label: label, description: option["description"] as? String ?? "")
            }
            guard !options.isEmpty else { return nil }
            return AgentQuestion(
                question: question,
                header: item["header"] as? String ?? "",
                options: options,
                multiSelect: item["multiSelect"] as? Bool ?? false
            )
        }
    }
}

/// Answers being picked for Claude's questions, shown one to a page.
struct QuestionDraft: Equatable {
    /// The question on screen.
    var page = 0
    /// Each question's text, with the labels picked for it.
    private(set) var selections: [String: Set<String>] = [:]
    /// Each question's text, with an answer of your own.
    private(set) var typed: [String: String] = [:]

    func isAnswered(_ question: AgentQuestion) -> Bool {
        selections[question.question]?.isEmpty == false
            || typed[question.question]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// The next question without an answer, going round from the one on screen; nil when no other
    /// is left.
    func nextPage(of questions: [AgentQuestion]) -> Int? {
        guard questions.count > 1 else { return nil }
        return (1..<questions.count).map { (page + $0) % questions.count }.first { !isAnswered(questions[$0]) }
    }

    // With one answer to give, picking an option and typing your own replace each other.
    mutating func pick(_ label: String, for question: AgentQuestion) {
        guard question.multiSelect else {
            selections[question.question] = [label]
            typed[question.question] = nil
            return
        }
        selections[question.question, default: []].formSymmetricDifference([label])
    }

    mutating func type(_ text: String, for question: AgentQuestion) {
        // Text fields also write their value back when they lose focus.
        guard text != typed[question.question] ?? "" else { return }
        typed[question.question] = text
        if !question.multiSelect, !text.isEmpty { selections[question.question] = nil }
    }
}

/// The terminal (or editor) an agent runs in, from the environment its hook ran with.
struct TerminalInfo: Equatable {
    var bundleID: String?
    var termProgram: String?
    var tty: String?
    var tmuxPane: String?

    init(environment: [String: String]) {
        termProgram = environment["TERM_PROGRAM"]
        tty = environment["tty"]
        tmuxPane = environment["TMUX_PANE"]
        bundleID = environment["__CFBundleIdentifier"] ?? Self.bundleID(forTermProgram: termProgram)
    }

    /// The app's name, e.g. "Ghostty".
    @MainActor var appName: String? {
        if let bundleID, let name = Self.appName(for: bundleID) { return name }
        return termProgram.map(Self.prettyTermProgram)
    }

    /// The app's icon, shown beside "Answer in Ghostty".
    @MainActor var appIcon: NSImage? {
        bundleID.flatMap(Self.appIcon(for:))
    }

    static func bundleID(forTermProgram program: String?) -> String? {
        switch program {
        case "Apple_Terminal": "com.apple.Terminal"
        case "iTerm.app": "com.googlecode.iterm2"
        case "ghostty": "com.mitchellh.ghostty"
        case "WarpTerminal": "dev.warp.Warp-Stable"
        case "WezTerm": "com.github.wez.wezterm"
        default: nil
        }
    }

    private static func prettyTermProgram(_ program: String) -> String {
        switch program {
        case "Apple_Terminal": "Terminal"
        case "iTerm.app": "iTerm"
        case "ghostty": "Ghostty"
        case "WarpTerminal": "Warp"
        case "vscode": "VS Code"
        default: program
        }
    }

    @MainActor private static var nameCache: [String: String] = [:]

    @MainActor private static func appName(for bundleID: String) -> String? {
        if let cached = nameCache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        nameCache[bundleID] = name
        return name
    }

    @MainActor private static var iconCache: [String: NSImage] = [:]

    @MainActor private static func appIcon(for bundleID: String) -> NSImage? {
        if let cached = iconCache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        iconCache[bundleID] = icon
        return icon
    }
}

/// Claude's subscription limits, from the status line data Claude Code passes to Perch.
struct AgentUsage: Equatable {
    struct Window: Equatable {
        /// 0–100.
        var usedPercent: Double
        var resetsAt: Date
    }

    var fiveHour: Window?
    var sevenDay: Window?

    init(fiveHour: Window?, sevenDay: Window?) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    /// Reads `rate_limits.five_hour` and `rate_limits.seven_day` from the status line JSON.
    init?(statusLine payload: [String: Any]) {
        guard let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let raw = limits[key] as? [String: Any],
                  let used = (raw["used_percentage"] as? NSNumber)?.doubleValue,
                  let resets = (raw["resets_at"] as? NSNumber)?.doubleValue
            else { return nil }
            return Window(usedPercent: used, resetsAt: Date(timeIntervalSince1970: resets))
        }
        fiveHour = window("five_hour")
        sevenDay = window("seven_day")
        if fiveHour == nil, sevenDay == nil { return nil }
    }
}

/// Short descriptions of tool calls, for the session card and approvals.
enum ToolDescription {
    /// "Writing middleware.ts", "Running npm test", …
    static func activity(tool: String, input: [String: Any]) -> String {
        let file = (input["file_path"] as? String ?? input["notebook_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "Bash":
            return "Running \(firstLine(input["command"] as? String ?? "a command", limit: 200))"
        case "Edit", "MultiEdit":
            return "Editing \(file ?? "a file")"
        case "Write":
            return "Writing \(file ?? "a file")"
        case "Read":
            return "Reading \(file ?? "a file")"
        case "NotebookEdit":
            return "Editing \(file ?? "a notebook")"
        case "Grep":
            return "Searching for “\(firstLine(input["pattern"] as? String ?? "", limit: 200))”"
        case "Glob":
            return "Finding \(firstLine(input["pattern"] as? String ?? "files", limit: 200))"
        case "WebFetch":
            let host = (input["url"] as? String).flatMap { URL(string: $0)?.host } ?? "a page"
            return "Fetching \(host)"
        case "WebSearch":
            return "Searching the web"
        case "Task", "Agent":
            return "Starting a subagent"
        case "TodoWrite":
            return "Updating its plan"
        case "AskUserQuestion":
            return "Asking you a question"
        case "ExitPlanMode":
            return "Presenting its plan"
        default:
            if tool.hasPrefix("mcp__") {
                let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
                return "Using \(parts.last.map(String.init) ?? tool)"
            }
            return "Using \(tool)"
        }
    }

    /// For beside the notch: ✎ middleware.ts, a terminal symbol with "npm run dev", …
    static func glance(tool: String, input: [String: Any]) -> AgentGlance {
        let file = (input["file_path"] as? String ?? input["notebook_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "Bash":
            return AgentGlance(symbol: "terminal", text: firstLine(input["command"] as? String ?? "command", limit: 200))
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            return AgentGlance(symbol: "pencil", text: file ?? "file")
        case "Read":
            return AgentGlance(symbol: "doc.text", text: file ?? "file")
        case "Grep", "Glob":
            return AgentGlance(symbol: "magnifyingglass", text: firstLine(input["pattern"] as? String ?? "search", limit: 200))
        case "WebFetch":
            return AgentGlance(symbol: "globe", text: (input["url"] as? String).flatMap { URL(string: $0)?.host } ?? "web")
        case "WebSearch":
            return AgentGlance(symbol: "globe", text: "web search")
        case "Task", "Agent":
            return AgentGlance(symbol: "person.2", text: "subagent")
        case "TodoWrite", "ExitPlanMode":
            return AgentGlance(symbol: "checklist", text: "plan")
        case "AskUserQuestion":
            return AgentGlance(symbol: "questionmark.bubble", text: "question")
        default:
            let name = tool.hasPrefix("mcp__") ? tool.split(separator: "_").last.map(String.init) ?? tool : tool
            return AgentGlance(symbol: "hammer", text: name)
        }
    }

    /// What an approval is about, in full: the command, file, URL or plan, else the whole input.
    static func detail(tool: String, input: [String: Any]) -> String {
        for key in ["command", "file_path", "notebook_path", "url", "query", "pattern", "plan", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return clipped(value)
            }
        }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else { return "" }
        return clipped(json)
    }

    /// `text` without surrounding blank lines, cut short if it is very long.
    private static func clipped(_ text: String, limit: Int = 4000) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }

    static func firstLine(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }
}
