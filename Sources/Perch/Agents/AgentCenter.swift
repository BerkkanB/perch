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

    var selectedSession: AgentSession? {
        selectedSessionID.flatMap { id in sessions.first { $0.id == id } }
    }

    let claude: ClaudeCodeIntegration

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let hud: HUDCenter
    @ObservationIgnored private var server: AgentSocketServer?
    /// Permission requests kept open until they're answered, by approval id.
    /// Exactly those in the sessions' `notchApprovals`; see `commit`.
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
        sessions.first { $0.approval?.isPutOff == false }
    }

    /// The sessions to stay awake for: any that work or have subagents, and as chosen in
    /// Settings, those with scripts that will end, with servers and monitors (which go on
    /// forever), and those waiting for you (which can't go on).
    var sessionsAtWork: [AgentSession] {
        sessions.filter { session in
            session.state == .working
                || !session.background.agents.isEmpty
                || (session.state == .waiting && prefs.awakeForWaiting)
                || session.background.shells.contains { $0.isFinite ? prefs.awakeForScripts : prefs.awakeForServers }
        }
    }

    var isGettingWorkDone: Bool { !sessionsAtWork.isEmpty }

    /// Their names, with why when it isn't the agent itself: "Fix the login, Export (1 script)".
    var namesAtWork: String? {
        let names = displayNames
        let list = sessionsAtWork.map { session in
            let name = names[session.id] ?? session.project
            switch session.state {
            case .working: return name
            case .waiting: return "\(name) (waiting for you)"
            default: return session.background.counts.map { "\(name) (\($0))" } ?? name
            }
        }
        return list.isEmpty ? nil : list.joined(separator: ", ")
    }

    /// Sessions working or waiting for you, most important first. With none of those, the ones
    /// whose subagents or scripts are still running.
    var activeSessions: [AgentSession] { Self.active(sessions) }

    nonisolated static func active(_ sessions: [AgentSession]) -> [AgentSession] {
        let active = sessions.filter { $0.state == .working || $0.state == .waiting }
        guard active.isEmpty else { return active }
        return sessions.filter { $0.state == .background }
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
        observeChanges { [weak self] in
            guard let self else { return }
            _ = prefs.sessionOrder
            // Outside the tracking closure, so only the setting is observed here.
            DispatchQueue.main.async { self.sort() }
        }

        do {
            try ClaudeCodeIntegration.ensurePerchDirectory()
            let server = AgentSocketServer(path: Self.socketPath) { [weak self] line, reply in
                Task { @MainActor in self?.receive(line, reply: reply) }
            }
            try server.start()
            self.server = server
        } catch AgentSocketError.alreadyRunning {
            serverError = "Another copy of Perch is receiving agent events."
            debugLog(.agents, "socket taken by another Perch")
        } catch {
            serverError = "Couldn't listen for agent events (\(error))."
            debugLog(.agents, "socket failed", ["error": .error(error)])
        }
        debugLog(.agents, "started", [
            "setups": .number(claude.folders.count), "connected": .number(claude.connected.count), "listening": .flag(server != nil),
        ])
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
    func answerLater(_ sessionID: String, request: UUID? = nil) {
        guard let approval = approval(request, of: sessionID) else { return }
        change(sessionID) { $0.updateRequest(approval.id) { $0.isPutOff = true } }
        debugLog(.agents, "request put off", ["session": .tag(sessionID)])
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

    /// What an answer is for. A button gives the `request` it was drawn for: another may have come
    /// up in its place by the time of the click. Without one, it's the one up now.
    private func approval(_ request: UUID?, of sessionID: String) -> PendingApproval? {
        let session = sessions.first { $0.id == sessionID }
        guard let request else { return session?.approval }
        return session?.notchApprovals.first { $0.id == request }
    }

    /// Answers the waiting permission request. Denying Claude's questions skips them. `reply` is
    /// what you typed for Claude to do instead.
    func decide(_ sessionID: String, request: UUID? = nil, allow: Bool, reply: String? = nil) {
        guard let approval = approval(request, of: sessionID) else { return }
        debugLog(.agents, "request decided", [
            "session": .tag(sessionID), "allow": .flag(allow), "typed": .flag(reply != nil), "held": .flag(held[approval.id] != nil),
        ])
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
        change(sessionID) { $0.settle(approval.id, activity: allow ? "Approved" : approval.questions.isEmpty ? "Denied" : "Skipped") }
    }

    /// Picks, types or turns the page in Claude's questions, without sending anything yet.
    func changeDraft(of approval: PendingApproval, _ change: (inout QuestionDraft) -> Void) {
        guard let id = session(asking: approval.id) else { return }
        self.change(id) { $0.updateRequest(approval.id) { change(&$0.draft) } }
    }

    /// The session with that request in the notch.
    private func session(asking approvalID: UUID) -> String? {
        sessions.first { $0.notchApprovals.contains { $0.id == approvalID } }?.id
    }

    /// Answers Claude's questions: `selections` maps each question's text to the labels picked,
    /// `typed` to an answer of your own.
    func answer(_ sessionID: String, request: UUID? = nil, selections: [String: Set<String>], typed: [String: String] = [:]) {
        guard let approval = approval(request, of: sessionID), !approval.questions.isEmpty else { return }
        debugLog(.agents, "questions answered", [
            "session": .tag(sessionID), "questions": .number(approval.questions.count), "typed": .number(typed.count),
            "held": .flag(held[approval.id] != nil),
        ])
        if let request = held.removeValue(forKey: approval.id) {
            let input = Self.answeredInput(request.input, questions: approval.questions, selections: selections, typed: typed)
            request.reply.send(Self.permissionReply(allow: true, updatedInput: input))
        }
        change(sessionID) { $0.settle(approval.id, activity: "Answered") }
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
        debugLog(.agents, "answer in app", ["session": .tag(sessionID), "desktop app": .flag(session.appSessionID != nil)])
        change(sessionID) { session in
            for approval in session.notchApprovals { session.leaveToApp(approval.id) }
        }
        TerminalJumper.jump(to: session)
    }

    func jump(to sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        debugLog(.agents, "open session", ["session": .tag(sessionID), "desktop app": .flag(session.appSessionID != nil)])
        TerminalJumper.jump(to: session)
    }

    /// Sets aside the question a session's turn ended with.
    func dismissQuestion(of sessionID: String) {
        change(sessionID) { $0.question = nil }
    }

    func dismiss(_ sessionID: String) {
        guard let old = sessions.first(where: { $0.id == sessionID }) else { return }
        commit(nil, replacing: old)
    }

    // MARK: Changing a session

    /// Changes a session you know of. Every change goes through here or `handle`.
    private func change(_ sessionID: String, _ change: (inout AgentSession) -> Void) {
        guard let old = sessions.first(where: { $0.id == sessionID }) else { return }
        var new = old
        change(&new)
        guard new != old else { return }
        commit(new, replacing: old)
    }

    /// The one place where the list of sessions changes, so whatever hangs on a session follows it:
    /// requests that are gone let go of their hooks, and news that isn't true any more goes.
    private func commit(_ new: AgentSession?, replacing old: AgentSession?) {
        let kept = Set(new?.notchApprovals.map(\.id) ?? [])
        for approval in old?.notchApprovals ?? [] where !kept.contains(approval.id) {
            held.removeValue(forKey: approval.id)?.reply.send(nil)
        }
        if let id = old?.id, let index = sessions.firstIndex(where: { $0.id == id }) {
            if let new { sessions[index] = new } else { sessions.remove(at: index) }
        } else if let new {
            sessions.append(new)
        }
        if let id = new?.id ?? old?.id { hud.sessionChanged(id, to: new) }
        sort()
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

    private func handle(event payload: [String: Any], environment: [String: String], reply: AgentReply) {
        guard let event = ClaudeEvent.read(payload, environment: environment) else {
            reply.send(nil)
            return
        }
        let id = event.sessionID
        let name = payload["hook_event_name"] as? String ?? ""
        if case .sessionEnded = event.kind {
            debugLog(.agents, "event", ["name": .event(name), "session": .tag(id)])
            dismiss(id)
            // Its scripts may go on without it.
            scanBackgroundSoon()
            reply.send(nil)
            return
        }

        let old = sessions.first { $0.id == id }
        var new = old ?? AgentSession(id: id, agent: event.agent, cwd: "")
        var keepsReplyOpen = false
        if case .asked(let approval) = event.kind, asksInNotch(terminal: event.terminal ?? new.terminal) {
            keepsReplyOpen = true
            held[approval.id] = HeldRequest(reply: reply, input: payload["tool_input"] as? [String: Any] ?? [:])
            reply.onHangUp { [weak self] in
                Task { @MainActor in self?.requestAbandoned(approval.id) }
            }
        }
        new.apply(event, asksInNotch: keepsReplyOpen)
        new.orderedAt = Self.orderedAt(after: new.orderedAt, stateChanged: new.state != old?.state)
        debugLog(.agents, "event", [
            "name": .event(name), "source": .source(payload["source"] as? String), "session": .tag(id), "agent": .tag(event.agentID),
            "tool": .tool(payload["tool_name"] as? String),
            "from": .state(old?.state), "to": .state(new.state), "asks": .flag(new.approval != nil),
            "subagents": .number(new.background.agents.count), "scripts": .number(new.background.shells.count),
        ])
        commit(new, replacing: old)
        tell(new, was: old?.state, event)
        if event.changesProcesses { scanBackgroundSoon() }
        watchBackground()
        if !keepsReplyOpen { reply.send(nil) }
    }

    /// Says what's new about a session after an event: beside the camera, and with a sound.
    private func tell(_ session: AgentSession, was old: AgentSession.State?, _ event: AgentEvent) {
        // Not done yet while its subagents or scripts run: it picks up again when they report back.
        // With a question it needs you, which says more than that it's done.
        if case .turnEnded = event.kind, session.isAllDone {
            tellFinished(session)
            return
        }
        guard session.state != old else { return }
        if session.state == .waiting, !prefs.agentAskSound.isEmpty { playSound(prefs.agentAskSound) }
        // Its last subagent reporting back isn't the end: the session goes on with what it found.
        guard prefs.agentDisplay != .never, session.state != .done else { return }
        hud.tell(News(rank: session.state == .waiting ? .needsYou : .update, session: session, seconds: Double(prefs.agentEventSeconds)))
    }

    /// Says "Done", once for each time a turn ends.
    private func tellFinished(_ session: AgentSession) {
        change(session.id) { $0.untoldFinish = nil }
        let showsSessions = prefs.agentDisplay != .never
        let message = prefs.agentShowsFinished && prefs.notchShowsHUD ? HUDMessage.done(session) : nil
        if message != nil || showsSessions {
            let seconds = showsSessions ? Double(prefs.agentEventSeconds) : HUDMessage.doneSeconds
            hud.tell(News(rank: .finished, session: session, message: message, seconds: seconds))
        }
        // Not while you're looking at it.
        if !isInFront(session.terminal), !prefs.agentDoneSound.isEmpty { playSound(prefs.agentDoneSound) }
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
        for entry in RunningSessions.read(from: connectedSessionFolders) where !sessions.contains(where: { $0.id == ClaudeEvent.sessionID(entry.id) }) {
            var session = AgentSession(
                id: ClaudeEvent.sessionID(entry.id), agent: .claude, cwd: entry.cwd,
                turn: entry.isBusy ? .running : .none, startedAt: entry.startedAt, updatedAt: entry.activeAt
            )
            session.title = entry.title
            session.orderedAt = entry.activeAt
            session.processID = entry.pid
            session.appSessionID = entry.appSessionID
            if entry.isDesktopApp {
                session.terminal = TerminalInfo(environment: ["__CFBundleIdentifier": "com.anthropic.claudefordesktop"])
            }
            commit(session, replacing: nil)
            readTranscript(of: entry.id)
            debugLog(.agents, "found running session", [
                "session": .tag(session.id), "busy": .flag(entry.isBusy), "desktop app": .flag(entry.isDesktopApp),
            ])
        }
        Task { await scanBackground() }
    }

    /// Fills in what a session found running was asked last, and the question it ended with.
    private func readTranscript(of rawID: String) {
        Task {
            let tail = await Task.detached(priority: .utility) { TranscriptTail.read(sessionID: rawID) }.value
            guard let tail else { return }
            change(ClaudeEvent.sessionID(rawID)) { session in
                // Its own events, if any came meanwhile, know better.
                guard session.lastPrompt == nil else { return }
                session.lastPrompt = tail.lastPrompt
                if session.turn != .running { session.question = tail.question }
            }
        }
    }

    /// Takes over what Claude Code says about its sessions: their names, and that one is idle after
    /// all. A turn you interrupt ends without an event.
    private func readSessionFiles() {
        for entry in RunningSessions.read(from: connectedSessionFolders) {
            change(ClaudeEvent.sessionID(entry.id)) { session in
                if let title = entry.title { session.title = title }
                if let id = entry.appSessionID { session.appSessionID = id }
                if entry.isIdle, session.updatedAt < .now.addingTimeInterval(-15) { endUnannounced(&session) }
            }
        }
    }

    private func endUnannounced(_ session: inout AgentSession) {
        let state = session.state
        guard session.endUnannounced() else { return }
        session.orderedAt = .now
        debugLog(.agents, "turn ended without an event", ["session": .tag(session.id), "was": .state(state)])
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
        let lookedAt = Date.now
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

        for session in sessions {
            guard let pid = session.processID, pids.contains(pid) else { continue }
            takeOver(shells: found[pid], in: session.id, lookedAt: lookedAt)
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
        settleFinished()
        scriptProcesses = [:]
        let background = Set(sessions.flatMap(\.background.shells).compactMap(\.pid))
        for pid in (found.values.joined().filter { background.contains($0.pid) } + left).flatMap(\.tree) {
            scriptProcesses[pid] = table.command(of: pid)
        }
        sort()
        watchBackground()
    }

    /// Takes over the shells found under a session's process at `lookedAt`, nil when that's gone, and
    /// says "Done" if they were all it waited for.
    private func takeOver(shells: [BackgroundShells.Found]?, in id: String, lookedAt: Date, now: Date = .now) {
        guard let old = sessions.first(where: { $0.id == id }) else { return }
        change(id) { session in
            if let shells {
                session.background.update(shells: shells, isTurnOver: session.turn != .running, lookedAt: lookedAt)
            } else {
                session.background = BackgroundWork()
                session.untoldFinish = nil
                endUnannounced(&session)
            }
            if session.turn != .running { session.background.forgetSilentAgents() }
            // Given up on, not done.
            if session.background.agents.count < old.background.agents.count { session.untoldFinish = nil }
            guard session.background != old.background else { return }
            debugLog(.agents, "background changed", [
                "session": .tag(id), "subagents": .number(session.background.agents.count),
                "scripts": .number(session.background.shells.count), "process gone": .flag(shells == nil),
            ])
        }
        if let new = sessions.first(where: { $0.id == id }), new.finishIsDue(since: old, now: now) { tellFinished(new) }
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
        guard let id = session(asking: requestID) else { return }
        debugLog(.agents, "request abandoned by its hook", ["session": .tag(id)])
        change(id) { $0.leaveToApp(requestID) }
    }

    /// Sessions move up at most this often while they only carry on.
    nonisolated static let reorderAfter: TimeInterval = 10

    /// A session's new place in the list after an event: now when its state changed (it asks you
    /// something, finishes, stops), else now only if its last place is `reorderAfter` old.
    nonisolated static func orderedAt(after previous: Date, stateChanged: Bool, now: Date = .now) -> Date {
        stateChanged || now.timeIntervalSince(previous) >= reorderAfter ? now : previous
    }

    /// In the order picked in Settings.
    private func sort() {
        let order = prefs.sessionOrder
        let sorted = sessions.sorted { order.puts($0, above: $1) }
        if sorted != sessions { sessions = sorted }
        let cutoff = Date.now.addingTimeInterval(-Self.foldAfter)
        let old = Set(sessions.filter { Self.isAtRest($0) && $0.updatedAt < cutoff }.map(\.id))
        if old != oldSessionIDs { oldSessionIDs = old }
    }

    /// Nothing runs in it and it asks nothing.
    nonisolated static func isAtRest(_ session: AgentSession) -> Bool {
        session.state == .done || session.state == .idle
    }

    /// The sessions the list writes out, and how many it leaves to "+5 more".
    func listedSessions() -> (shown: [AgentSession], hidden: Int) {
        Self.listed(sessions, old: oldSessionIDs, showsAll: showsAllSessions)
    }

    nonisolated static func listed(_ sessions: [AgentSession], old: Set<String>, showsAll: Bool) -> (shown: [AgentSession], hidden: Int) {
        let limit = showsAll ? maxListed : 4
        // Always at least one, however old.
        var shown = showsAll ? sessions : sessions.enumerated().filter { $0.offset == 0 || !old.contains($0.element.id) }.map(\.element)
        if shown.count > limit {
            // Orders other than "Needs you first" can put one that waits for you far down; it
            // still isn't left out. The rest give way from the bottom.
            let room = max(0, limit - shown.filter { $0.state == .waiting }.count)
            let others = Set(shown.filter { $0.state != .waiting }.prefix(room).map(\.id))
            shown = Array(shown.filter { $0.state == .waiting || others.contains($0.id) }.prefix(limit))
        }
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

    /// "Done" is news for this long. Then the session only waits for your next prompt.
    nonisolated static let doneFor: TimeInterval = 5 * 60

    func settleFinished(now: Date = .now) {
        // Not before it was told: its last script may have ended just now, long after the turn.
        for session in sessions
        where session.state == .done && session.untoldFinish == nil && now.timeIntervalSince(session.updatedAt) >= Self.doneFor {
            change(session.id) { $0.forgetFinish() }
        }
    }

    private func removeStaleSessions() {
        settleFinished()
        let cutoff = Date().addingTimeInterval(-8 * 60 * 60)
        let stale = sessions.filter { Self.isStale($0, before: cutoff) }
        guard !stale.isEmpty else { return }
        stale.forEach { commit(nil, replacing: $0) }
        debugLog(.agents, "stale sessions dropped", ["count": .number(stale.count)])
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
        change(sessionID) {
            $0.title = title
            $0.background.shells = shells
        }
        self.leftovers = leftovers
    }

    /// A look at the processes that found `shells` under the session's.
    func simulate(found shells: [BackgroundShells.Found], in sessionID: String, now: Date) {
        takeOver(shells: shells, in: sessionID, lookedAt: now, now: now)
        settleFinished()
    }

    func simulateUsage(_ usage: AgentUsage) {
        self.usage = usage
    }
    #endif
}
