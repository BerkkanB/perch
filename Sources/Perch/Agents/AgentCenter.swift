import AppKit
import Observation
import OSLog

/// Tracks coding agent sessions from the events `perch-hook` forwards, holds permission requests
/// until they are answered in the notch, and keeps Claude's usage limits.
@MainActor
@Observable
final class AgentCenter {
    /// Waiting for you first, then the rest, the latest event first (see `orderedAt`).
    private(set) var sessions: [AgentSession] = []
    private var oldSessionIDs: Set<String> = []
    /// "+5 more" was clicked.
    var showsAllSessions = false
    private(set) var usage: AgentUsage?
    private(set) var serverError: String?
    /// The session whose agents and steps are listed under the readings.
    var selectedSessionID: String?
    /// Scripts an agent started that go on without it, with nothing left to end them.
    private(set) var leftovers: [BackgroundWork.Shell] = []
    /// The scripts being stopped, by process.
    private(set) var stopping: Set<Int32> = []
    /// Requests you put off: they wait in the list, without opening the notch.
    private var putOff: Set<UUID> = []

    var selectedSession: AgentSession? {
        selectedSessionID.flatMap { id in sessions.first { $0.id == id } }
    }

    let claude: ClaudeCodeIntegration

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let hud: HUDCenter
    @ObservationIgnored private var server: AgentSocketServer?
    /// Permission requests kept open until they're answered, by approval id.
    @ObservationIgnored private var held: [UUID: HeldRequest] = [:]
    @ObservationIgnored private var cleanupTimer: Timer?
    /// Looks for background shells while there are sessions: nothing announces that one ended.
    @ObservationIgnored private var backgroundTimer: Timer?
    /// The processes seen under sessions' scripts, with their commands, to know them by once their
    /// session is gone.
    @ObservationIgnored private var scriptProcesses: [Int32: String] = [:]
    /// Plays a system sound by name; silent until `start`, so in tests and snapshots.
    @ObservationIgnored var playSound: (String) -> Void = { _ in }
    /// The bundle id of the app in front; replaced in tests.
    @ObservationIgnored var frontmostBundleID: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    /// Event names and session ids only (never prompts or commands): `log show --predicate 'subsystem == "com.berkkanbutun.perch"' --info`.
    @ObservationIgnored private let log = Logger(subsystem: "com.berkkanbutun.perch", category: "agents")

    static var socketPath: String {
        ProcessInfo.processInfo.environment["PERCH_SOCKET"] ?? ClaudeCodeIntegration.perchDirectory.appendingPathComponent("agent.sock").path
    }

    init(prefs: Preferences, hud: HUDCenter) {
        self.prefs = prefs
        self.hud = hud
        claude = ClaudeCodeIntegration()
    }

    var pendingApproval: AgentSession? {
        sessions.first { $0.approval != nil }
    }

    /// The request that opens the notch: the first you haven't put off.
    var openingApproval: AgentSession? {
        sessions.first { session in session.approval.map { !putOff.contains($0.id) } ?? false }
    }

    func isPutOff(_ approval: PendingApproval) -> Bool { putOff.contains(approval.id) }

    /// The sessions to stay awake for: any that work or have subagents, and as chosen in
    /// Settings, those with scripts that will end, with servers and monitors (which go on
    /// forever), and those waiting for you (which can't go on).
    var sessionsAtWork: [AgentSession] {
        sessions.filter { session in
            session.state == .working
                || !session.background.agents.isEmpty
                || (session.shownState == .waiting && prefs.awakeForWaiting)
                || session.background.shells.contains { $0.isFinite ? prefs.awakeForScripts : prefs.awakeForServers }
        }
    }

    var isGettingWorkDone: Bool { !sessionsAtWork.isEmpty }

    /// Their names, with why when it isn't the agent itself: "Fix the login, Export (1 script)".
    var namesAtWork: String? {
        let names = displayNames
        let list = sessionsAtWork.map { session in
            let name = names[session.id] ?? session.project
            switch session.shownState {
            case .working: return name
            case .waiting: return "\(name) (waiting for you)"
            default: return session.background.counts.map { "\(name) (\($0))" } ?? name
            }
        }
        return list.isEmpty ? nil : list.joined(separator: ", ")
    }

    /// Sessions working or waiting for you, most important first. With none of those, the ones
    /// whose subagents or scripts are still running.
    var activeSessions: [AgentSession] {
        let active = sessions.filter { $0.shownState == .working || $0.shownState == .waiting }
        guard active.isEmpty else { return active }
        return sessions.filter { $0.shownState == .background }
    }

    /// The session whose state just changed (it asks, finishes, starts work): the collapsed notch
    /// shows it for `spotlightSeconds`, whatever else waits, then goes back to the rest. A
    /// finished one is gone from the notch after that.
    private(set) var spotlightID: String?
    @ObservationIgnored private var spotlightTask: Task<Void, Never>?
    nonisolated static let spotlightSeconds: Double = 8

    private func spotlight(_ sessionID: String) {
        spotlightID = sessionID
        spotlightTask?.cancel()
        spotlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.spotlightSeconds))
            guard !Task.isCancelled, self?.spotlightID == sessionID else { return }
            self?.spotlightID = nil
        }
    }

    /// Where the connected setups list their running sessions. One that isn't connected sends no
    /// events, so its sessions would sit there unchanging.
    private var connectedSessionFolders: [URL] {
        claude.folders.filter(claude.isConnected).map { $0.appendingPathComponent("sessions") }
    }

    /// A Claude Code setup was connected or disconnected: pick up the sessions already running.
    func claudeConnectionChanged() {
        if claude.isConnected, server != nil { findRunningSessions() }
    }

    // MARK: Lifecycle

    func start() {
        claude.refresh()
        claude.updateInstalledHelperIfNeeded()
        claude.addMissingEventsIfNeeded()
        playSound = { NSSound(named: $0)?.play() }

        do {
            try ClaudeCodeIntegration.ensurePerchDirectory()
            let server = AgentSocketServer(path: Self.socketPath) { [weak self] line, reply in
                Task { @MainActor in self?.receive(line, reply: reply) }
            }
            try server.start()
            self.server = server
        } catch AgentSocketError.alreadyRunning {
            serverError = "Another copy of Perch is receiving agent events."
        } catch {
            serverError = "Couldn't listen for agent events (\(error))."
        }
        if claude.isConnected, server != nil { findRunningSessions() }

        // Sessions that crashed never send SessionEnd; drop them after a long quiet spell.
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeStaleSessions() }
        }
    }

    func stop() {
        for request in held.values { request.reply.send(nil) }
        held.removeAll()
        server?.stop()
    }

    // MARK: Actions

    /// Opens a session's details in the list, or closes them if they're open.
    func toggleDetails(of sessionID: String) {
        selectedSessionID = selectedSessionID == sessionID ? nil : sessionID
    }

    /// Puts a request off: the notch closes, and the request stays in the list to answer there or
    /// in the agent's app.
    func answerLater(_ sessionID: String) {
        guard let approval = sessions.first(where: { $0.id == sessionID })?.approval else { return }
        putOff.insert(approval.id)
    }

    /// Ends a background script with everything it started.
    func stop(_ shell: BackgroundWork.Shell) {
        guard let pid = shell.pid, stopping.insert(pid).inserted else { return }
        Task {
            await BackgroundShells.stop(pid, command: shell.command)
            await scanBackground()
            stopping.remove(pid)
        }
    }

    /// Answers the waiting permission request. Denying Claude's questions skips them. `reply` is
    /// what you typed for Claude to do instead.
    func decide(_ sessionID: String, allow: Bool, reply: String? = nil) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let approval = sessions[index].approval else { return }
        if let request = held.removeValue(forKey: approval.id) {
            let message = if let reply {
                "The user doesn't want this and says: \(reply)"
            } else {
                approval.questions.isEmpty ? "Denied from Perch." : "The user skipped these questions in Perch."
            }
            // Allowing hands the input back unchanged: tools like ExitPlanMode don't run on a bare "allow".
            request.reply.send(allow
                ? Self.permissionReply(allow: true, updatedInput: request.input)
                : Self.permissionReply(allow: false, message: message))
        }
        settle(index, activity: allow ? "Approved" : approval.questions.isEmpty ? "Denied" : "Skipped")
    }

    /// Answers Claude's questions: `selections` maps each question's text to the labels picked,
    /// `typed` to an answer of your own.
    func answer(_ sessionID: String, selections: [String: Set<String>], typed: [String: String] = [:]) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let approval = sessions[index].approval, !approval.questions.isEmpty else { return }
        if let request = held.removeValue(forKey: approval.id) {
            let input = Self.answeredInput(request.input, questions: approval.questions, selections: selections, typed: typed)
            request.reply.send(Self.permissionReply(allow: true, updatedInput: input))
        }
        settle(index, activity: "Answered")
    }

    private func settle(_ index: Int, activity: String) {
        sessions[index].approval = nil
        sessions[index].state = sessions[index].isTurnOver ? .done : .working
        sessions[index].activity = activity
        sort()
    }

    /// The hook's reply to a permission request.
    nonisolated static func permissionReply(allow: Bool, updatedInput: [String: Any]? = nil, message: String? = nil) -> Data? {
        var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if let updatedInput { decision["updatedInput"] = updatedInput }
        if let message { decision["message"] = message }
        let output = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        return try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
    }

    /// AskUserQuestion's input with `answers` added, as Claude Code expects: each question's text
    /// maps to the picked labels in Claude's order, then what you typed, joined with ", " when
    /// there are several.
    nonisolated static func answeredInput(
        _ input: [String: Any], questions: [AgentQuestion], selections: [String: Set<String>], typed: [String: String] = [:]
    ) -> [String: Any] {
        var answers: [String: String] = [:]
        for question in questions {
            var picked = question.options.map(\.label).filter { selections[question.question]?.contains($0) == true }
            if let own = typed[question.question]?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { picked.append(own) }
            if !picked.isEmpty { answers[question.question] = picked.joined(separator: ", ") }
        }
        var updated = input
        updated["answers"] = answers
        return updated
    }

    /// Leaves the decision to the agent's own prompt in its terminal, and brings that forward.
    func answerInApp(_ sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        clearApproval(of: sessionID)
        TerminalJumper.jump(to: session)
    }

    func jump(to sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        TerminalJumper.jump(to: session)
    }

    /// Sets aside the question a session's turn ended with.
    func dismissQuestion(of sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].question = nil
        sort()
    }

    func dismiss(_ sessionID: String) {
        clearApproval(of: sessionID)
        sessions.removeAll { $0.id == sessionID }
    }

    // MARK: Events

    private func receive(_ line: Data, reply: AgentReply) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = message["payload"] as? [String: Any]
        else {
            reply.send(nil)
            return
        }

        switch message["kind"] as? String {
        case "statusline":
            if let usage = AgentUsage(statusLine: payload) { self.usage = usage }
            reply.send(nil)
        case "hook":
            let environment = message["env"] as? [String: String] ?? [:]
            handle(event: payload, environment: environment, reply: reply)
        default:
            reply.send(nil)
        }
    }

    private func handle(event: [String: Any], environment: [String: String], reply: AgentReply) {
        guard let name = event["hook_event_name"] as? String,
              let rawID = event["session_id"] as? String
        else {
            reply.send(nil)
            return
        }
        let id = "claude:\(rawID)"
        log.info("\(name, privacy: .public) session \(rawID.prefix(8), privacy: .public)")
        let tool = event["tool_name"] as? String ?? "Tool"
        let input = event["tool_input"] as? [String: Any] ?? [:]

        if name == "SessionEnd" {
            dismiss(id)
            // Its scripts may go on without it.
            scanBackgroundSoon()
            reply.send(nil)
            return
        }

        var session = sessions.first { $0.id == id } ?? AgentSession(
            id: id, agent: .claude, cwd: event["cwd"] as? String ?? "",
            state: .idle, startedAt: .now, updatedAt: .now
        )
        if let cwd = event["cwd"] as? String, !cwd.isEmpty { session.cwd = cwd }
        if !environment.isEmpty { session.terminal = TerminalInfo(environment: environment) }
        if let pid = environment["agent_pid"].flatMap(Int32.init) { session.processID = pid }
        session.updatedAt = .now
        let wasWaiting = session.shownState == .waiting
        let stateBefore = sessions.first { $0.id == id }?.shownState

        /// The subagent this event is about or from; nil for the main conversation.
        let agentID = (event["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        // A later event from whoever asked means the request was settled elsewhere (in the
        // terminal, say). Other agents of the session carry on meanwhile.
        if name != "PermissionRequest", name != "Notification", let approval = session.approval, approval.agentID == agentID {
            held.removeValue(forKey: approval.id)?.reply.send(nil)
            session.approval = nil
        }

        // Subagents use tools after the turn has ended, too; that doesn't make it a turn again.
        if agentID == nil, ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"].contains(name) {
            session.isTurnOver = false
        }
        let busyState: AgentSession.State = session.isTurnOver ? .done : .working

        var keepReplyOpen = false
        switch name {
        case "SessionStart":
            session.state = .idle
            session.activity = nil
            session.isTurnOver = true
            // Compacting starts the session anew in the middle of things; the rest starts empty.
            if event["source"] as? String != "compact" {
                session.background = BackgroundWork()
                session.plan = nil
                // Resuming leaves the question open; a new or cleared session has none.
                if event["source"] as? String != "resume" { session.question = nil }
            }
        case "SubagentStart":
            if let agentID { session.background.start(agentID, type: event["agent_type"] as? String) }
        case "SubagentStop":
            if let agentID { session.background.agents[agentID] = nil }
        case "UserPromptSubmit":
            // What Claude Code sends by itself, such as "<task-notification>" when background work
            // ends, isn't your prompt.
            if let prompt = event["prompt"] as? String, !TranscriptTail.isFromClaudeCode(prompt) {
                session.lastPrompt = ToolDescription.firstLine(prompt, limit: 300)
            }
            // A message sent while it works doesn't end the plan it's working through.
            if session.state != .working, session.state != .waiting { session.plan = nil }
            session.question = nil
            session.isTurnOver = false
            session.state = .working
            session.turnStartedAt = .now
            session.activity = "Thinking…"
            session.glance = AgentGlance(symbol: nil, text: "thinking")
            // The session may have a name by now.
            scanBackgroundSoon()
        case "PreToolUse":
            session.state = busyState
            if let agentID {
                let activity = ToolDescription.activity(tool: tool, input: input)
                session.background.update(agentID, type: event["agent_type"] as? String, activity: activity)
            } else if tool == "Agent" || tool == "Task" {
                session.background.ask(input)
            }
            if tool == "Monitor" || input["run_in_background"] as? Bool == true {
                session.background.expect(input, isMonitor: tool == "Monitor")
                scanBackgroundSoon()
            }
            if AgentPlan.isPlanTool(tool) {
                if agentID == nil {
                    session.plan = AgentPlan.updating(session.plan, tool: tool, input: input)
                    if AgentPlan.isWrapUp(tool) { session.question = TurnQuestion(wrapUp: input) }
                }
            } else if busyState == .working {
                session.activity = ToolDescription.activity(tool: tool, input: input)
                session.glance = ToolDescription.glance(tool: tool, input: input)
            }
        case "PostToolUse", "PostToolUseFailure":
            session.state = busyState
        case "PermissionRequest":
            if let old = session.approval { held.removeValue(forKey: old.id)?.reply.send(nil) }
            if asksInNotch(terminal: session.terminal) {
                let approval = PendingApproval(tool: tool, input: input, agentID: agentID)
                session.approval = approval
                held[approval.id] = HeldRequest(reply: reply, input: input)
                keepReplyOpen = true
                let requestID = approval.id
                reply.onHangUp { [weak self] in
                    Task { @MainActor in self?.requestAbandoned(requestID) }
                }
            }
            session.state = .waiting
            session.activity = ToolDescription.activity(tool: tool, input: input)
        case "Notification":
            if event["notification_type"] as? String == "permission_prompt" {
                session.state = .waiting
            } else if event["notification_type"] as? String == "idle_prompt" {
                session.state = session.state == .done ? .done : .idle
                session.isTurnOver = true
                session.plan = nil
                scanBackgroundSoon()
            }
        case "Stop":
            session.state = .done
            session.isTurnOver = true
            session.activity = nil
            session.glance = nil
            session.plan = nil
            session.background.turnEnded()
            session.background.reconcile(stopEvent: event, looksUpShells: session.processID != nil)
            // A request of a subagent that isn't running any more has nobody waiting for it.
            if let approval = session.approval, let asker = approval.agentID,
               event["background_tasks"] != nil, session.background.agents[asker] == nil {
                held.removeValue(forKey: approval.id)?.reply.send(nil)
                session.approval = nil
            }
            scanBackgroundSoon()
            // Not done yet while its subagents run: it picks up again when they report back.
            // With a question it needs you, which says more than that it's done.
            if session.background.agents.isEmpty, session.question == nil {
                if prefs.agentShowsFinished, prefs.notchShowsHUD {
                    let elapsed = session.turnStartedAt.map { Date.now.timeIntervalSince($0) }
                    hud.show(.done(session.title ?? session.project, after: elapsed), for: HUDMessage.doneSeconds)
                }
                // Not while you're looking at it.
                if !isInFront(session.terminal), !prefs.agentDoneSound.isEmpty { playSound(prefs.agentDoneSound) }
            }
        case "StopFailure":
            session.state = .idle
            session.isTurnOver = true
            session.activity = "Stopped with an error"
            session.plan = nil
            scanBackgroundSoon()
        default:
            break
        }
        // Still waiting for you, whatever its other agents did.
        if session.approval != nil { session.state = .waiting }
        if session.shownState == .waiting, !wasWaiting, !prefs.agentAskSound.isEmpty { playSound(prefs.agentAskSound) }
        session.orderedAt = Self.orderedAt(after: session.orderedAt, stateChanged: session.shownState != stateBefore)
        if session.shownState != stateBefore { spotlight(id) }

        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        sort()
        watchBackground()
        if !keepReplyOpen { reply.send(nil) }
    }

    // MARK: Background work

    /// Counts background shells a moment after a turn ends, once its last commands and hooks are gone.
    private func scanBackgroundSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            await self?.scanBackground()
        }
    }

    /// Adds the sessions that were already running, which may be quiet for a long time.
    private func findRunningSessions() {
        for entry in RunningSessions.read(from: connectedSessionFolders) where !sessions.contains(where: { $0.id == "claude:\(entry.id)" }) {
            var session = AgentSession(
                id: "claude:\(entry.id)", agent: .claude, cwd: entry.cwd,
                state: entry.isBusy ? .working : .idle, startedAt: entry.startedAt, updatedAt: entry.activeAt
            )
            session.title = entry.title
            session.orderedAt = entry.activeAt
            session.processID = entry.pid
            session.appSessionID = entry.appSessionID
            session.isTurnOver = !entry.isBusy
            if entry.isDesktopApp {
                session.terminal = TerminalInfo(environment: ["__CFBundleIdentifier": "com.anthropic.claudefordesktop"])
            }
            sessions.append(session)
            readTranscript(of: entry.id)
        }
        sort()
        Task { await scanBackground() }
    }

    /// Fills in what a session found running was asked last, and the question it ended with.
    private func readTranscript(of rawID: String) {
        Task {
            let tail = await Task.detached(priority: .utility) { TranscriptTail.read(sessionID: rawID) }.value
            guard let tail, let index = sessions.firstIndex(where: { $0.id == "claude:\(rawID)" }),
                  // Its own events, if any came meanwhile, know better.
                  sessions[index].lastPrompt == nil
            else { return }
            sessions[index].lastPrompt = tail.lastPrompt
            if sessions[index].isTurnOver { sessions[index].question = tail.question }
            sort()
        }
    }

    /// Takes over what Claude Code says about its sessions: their names, and that one is idle after
    /// all. A turn you interrupt ends without an event.
    private func readSessionFiles() {
        let entries = Dictionary(RunningSessions.read(from: connectedSessionFolders).map { ("claude:\($0.id)", $0) }, uniquingKeysWith: { $1 })
        for index in sessions.indices {
            guard let entry = entries[sessions[index].id] else { continue }
            if let title = entry.title, title != sessions[index].title { sessions[index].title = title }
            if let id = entry.appSessionID, id != sessions[index].appSessionID { sessions[index].appSessionID = id }
            if entry.isIdle, sessions[index].updatedAt < .now.addingTimeInterval(-15) { turnEndedUnannounced(index) }
        }
    }

    /// The session turns out not to be busy, though no event said so: it was interrupted, or its
    /// process is gone.
    private func turnEndedUnannounced(_ index: Int) {
        let state = sessions[index].state
        guard state == .working || (state == .waiting && sessions[index].approval == nil) else { return }
        sessions[index].state = .idle
        sessions[index].isTurnOver = true
        sessions[index].plan = nil
        sessions[index].orderedAt = .now
    }

    private func watchBackground() {
        let needed = sessions.contains { $0.processID != nil } || !leftovers.isEmpty
        guard needed != (backgroundTimer != nil) else { return }
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        guard needed else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.scanBackground() } }
        }
        timer.tolerance = 4
        backgroundTimer = timer
    }

    private func scanBackground() async {
        // Not in tests and snapshots, whose sessions are made up.
        guard server != nil else { return }
        readSessionFiles()
        guard let table = await BackgroundShells.table() else { return }
        let pids = Set(sessions.compactMap(\.processID))
        var found = table.shells(under: pids)
        var left = table.leftovers(known: scriptProcesses)
        let ports = await BackgroundShells.ports(of: (found.values.joined() + left).flatMap(\.tree))
        func addPorts(_ script: inout BackgroundShells.Found) {
            script.ports = Set(script.tree.flatMap { ports[$0] ?? [] }).sorted()
        }
        for pid in found.keys { for index in found[pid]!.indices { addPorts(&found[pid]![index]) } }
        for index in left.indices { addPorts(&left[index]) }

        for index in sessions.indices {
            guard let pid = sessions[index].processID, pids.contains(pid) else { continue }
            var background = sessions[index].background
            if let shells = found[pid] {
                background.update(shells: shells, isTurnOver: sessions[index].isTurnOver)
            } else {
                background = BackgroundWork()
                turnEndedUnannounced(index)
            }
            if sessions[index].isTurnOver { background.forgetSilentAgents() }
            if background != sessions[index].background { sessions[index].background = background }
        }

        let known = leftovers
        let nowLeft = left.map { script in
            BackgroundWork.Shell(
                task: script.title, pid: script.pid, command: script.command,
                startedAt: known.first { $0.pid == script.pid }?.startedAt ?? .now.addingTimeInterval(-script.age),
                ports: script.ports, memory: script.memory
            )
        }
        if nowLeft != leftovers { leftovers = nowLeft }
        scriptProcesses = [:]
        let background = Set(sessions.flatMap(\.background.shells).compactMap(\.pid))
        for pid in (found.values.joined().filter { background.contains($0.pid) } + left).flatMap(\.tree) {
            scriptProcesses[pid] = table.command(of: pid)
        }
        sort()
        watchBackground()
    }

    /// Whether a permission request waits in the notch. Not while you're already in the app the
    /// agent runs in (its terminal, editor or the Claude app): its own prompt is right there.
    private func asksInNotch(terminal: TerminalInfo?) -> Bool {
        guard prefs.agentApprovalsInNotch else { return false }
        return !prefs.agentApprovalsSkipWhenInFront || !isInFront(terminal)
    }

    private func isInFront(_ terminal: TerminalInfo?) -> Bool {
        terminal?.bundleID.map { $0 == frontmostBundleID() } ?? false
    }

    /// The hook that brought a request is gone, so an answer wouldn't get anywhere. The agent's
    /// own prompt may still be open, unless the turn is over.
    private func requestAbandoned(_ requestID: UUID) {
        held.removeValue(forKey: requestID)?.reply.send(nil)
        guard let index = sessions.firstIndex(where: { $0.approval?.id == requestID }) else { return }
        sessions[index].approval = nil
        if sessions[index].isTurnOver { sessions[index].state = .done }
        sort()
    }

    private func clearApproval(of sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let approval = sessions[index].approval else { return }
        held.removeValue(forKey: approval.id)?.reply.send(nil)
        sessions[index].approval = nil
        sessions[index].state = sessions[index].isTurnOver ? .done : .working
        sort()
    }

    /// Sessions move up at most this often while they only carry on.
    nonisolated static let reorderAfter: TimeInterval = 10

    /// A session's new place in the list after an event: now when its state changed (it asks you
    /// something, finishes, stops), else now only if its last place is `reorderAfter` old.
    nonisolated static func orderedAt(after previous: Date, stateChanged: Bool, now: Date = .now) -> Date {
        stateChanged || now.timeIntervalSince(previous) >= reorderAfter ? now : previous
    }

    /// Those waiting for you first, then the rest; the latest event first within each.
    private func sort() {
        let sorted = sessions.sorted {
            let asks = ($0.shownState == .waiting, $1.shownState == .waiting)
            if asks.0 != asks.1 { return asks.0 }
            return $0.orderedAt != $1.orderedAt ? $0.orderedAt > $1.orderedAt : $0.id < $1.id
        }
        if sorted != sessions { sessions = sorted }
        let cutoff = Date.now.addingTimeInterval(-Self.foldAfter)
        let old = Set(sessions.filter { Self.isAtRest($0) && $0.updatedAt < cutoff }.map(\.id))
        if old != oldSessionIDs { oldSessionIDs = old }
    }

    /// Nothing runs in it and it asks nothing.
    nonisolated static func isAtRest(_ session: AgentSession) -> Bool {
        session.shownState == .done || session.shownState == .idle
    }

    /// The sessions the list writes out, and how many it leaves to "+5 more".
    func listedSessions() -> (shown: [AgentSession], hidden: Int) {
        Self.listed(sessions, old: oldSessionIDs, showsAll: showsAllSessions)
    }

    nonisolated static func listed(_ sessions: [AgentSession], old: Set<String>, showsAll: Bool) -> (shown: [AgentSession], hidden: Int) {
        // Always at least one, however old.
        let shown = showsAll
            ? Array(sessions.prefix(maxListed))
            : Array(sessions.enumerated().filter { $0.offset == 0 || !old.contains($0.element.id) }.map(\.element).prefix(4))
        return (shown, sessions.count - shown.count)
    }

    /// More wouldn't fit on a laptop's screen.
    nonisolated static let maxListed = 12
    /// Sessions at rest for this long are left to "+5 more".
    nonisolated static let foldAfter: TimeInterval = 60 * 60

    /// Names to show: the session's own in Claude Code. Until it has one, the project, plus a few
    /// words of the prompt when two sessions share one.
    static func displayNames(for sessions: [AgentSession], usingTitles: Bool = true) -> [String: String] {
        let counts = Dictionary(grouping: sessions, by: \.project).mapValues(\.count)
        var names: [String: String] = [:]
        for session in sessions {
            if usingTitles, let title = session.title {
                names[session.id] = title
                continue
            }
            guard counts[session.project, default: 0] > 1 else {
                names[session.id] = session.project
                continue
            }
            let words = session.lastPrompt?.split(separator: " ").prefix(3).joined(separator: " ")
                .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            let tag = words.flatMap { $0.isEmpty ? nil : ToolDescription.firstLine($0, limit: 20) }
                ?? session.terminal?.tty.map { ($0 as NSString).lastPathComponent }
                ?? String(session.id.suffix(4))
            names[session.id] = "\(session.project) · \(tag)"
        }
        return names
    }

    var displayNames: [String: String] {
        Self.displayNames(for: sessions)
    }

    private func removeStaleSessions() {
        let cutoff = Date().addingTimeInterval(-8 * 60 * 60)
        sessions.removeAll { Self.isStale($0, before: cutoff) }
    }

    /// Quiet since `cutoff`, with nothing running and nothing for you to answer.
    nonisolated static func isStale(_ session: AgentSession, before cutoff: Date) -> Bool {
        session.approval == nil && session.question == nil && session.background.isEmpty && session.updatedAt < cutoff
    }

    /// A permission request kept open until it's answered: where the answer goes, and the tool
    /// input to send back with Claude's answers.
    private struct HeldRequest {
        let reply: AgentReply
        let input: [String: Any]
    }

    #if DEBUG
    /// For snapshots: feeds an event as if it came from `perch-hook`.
    func simulate(_ event: [String: Any], environment: [String: String] = [:]) {
        handle(event: event, environment: environment, reply: AgentReply(fd: -1))
    }

    func simulate(title: String? = nil, shells: [BackgroundWork.Shell], in sessionID: String, leftovers: [BackgroundWork.Shell] = []) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].title = title
        sessions[index].background.shells = shells
        self.leftovers = leftovers
    }

    func simulateUsage(_ usage: AgentUsage) {
        self.usage = usage
    }
    #endif
}
