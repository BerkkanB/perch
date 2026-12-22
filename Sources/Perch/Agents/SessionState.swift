import Foundation

// A session's state machine. A session keeps facts: whether its turn runs, who waits for an answer,
// the question it ended with, what runs in the background. Its `state` is always worked out from
// them, in one order, so no two places can disagree about it. The facts change here, and only here.

extension AgentSession {
    enum State: Equatable, CaseIterable {
        /// Nothing goes on: it waits for your next prompt.
        case idle
        /// Thinking or using tools.
        case working
        /// Needs you: your approval or answers, or it ended its turn with a question.
        case waiting
        /// Just finished its turn.
        case done
        /// Finished its turn, with subagents or shells still running.
        case background
    }

    /// The main conversation's turn. Its subagents may send events when it's over, too.
    enum Turn: Equatable {
        case running
        case finished
        /// Not begun, interrupted or failed, or finished a while ago.
        case none
    }

    /// Somebody in the session who can't go on without you.
    struct Request: Equatable {
        enum Place: Equatable {
            /// Held by Perch, to answer in the notch.
            case notch
            /// In the agent's own app or terminal.
            case app
        }

        /// What's asked. Nil when all that's known is that some prompt is open.
        var approval: PendingApproval?
        var place: Place
    }

    /// What it's doing, from the facts, the one that matters most to you first.
    var state: State {
        if !requests.isEmpty { return .waiting }
        if turn == .running { return .working }
        if question != nil { return .waiting }
        if !background.isEmpty { return .background }
        return turn == .finished ? .done : .idle
    }

    /// Its turn is over, and nobody in it waits for you or will wake it up again.
    var isTurnComplete: Bool {
        turn == .finished && state != .waiting && background.agents.isEmpty
    }

    /// The same, with no script left whose end it waits for either. Servers and monitors go on
    /// for good, so they don't count, nor does a script whose end Perch couldn't see.
    var isAllDone: Bool {
        isTurnComplete && !background.shells.contains(where: \.isAwaited)
    }

    /// Whether to say "Done" now, after a look at the processes; `old` is how it was before that.
    /// A script that ended during the turn is only missed here, a moment after it. When one ends
    /// later, the agent usually goes on with what came out, so that waits for the next look.
    func finishIsDue(since old: AgentSession, now: Date = .now) -> Bool {
        guard isAllDone, let untoldFinish else { return false }
        let running = Set(background.shells.compactMap(\.pid))
        let hasEnded = old.background.shells.contains { $0.pid.map { !running.contains($0) } ?? false }
        return !hasEnded || now.timeIntervalSince(untoldFinish) < 10
    }

    /// The request to answer in the notch now: the first you haven't put off, if any.
    var approval: PendingApproval? { notchApprovals.first { !$0.isPutOff } ?? notchApprovals.first }

    var notchApprovals: [PendingApproval] {
        requests.compactMap { $0.place == .notch ? $0.approval : nil }
    }

    /// What it asks: the request on its card, else one in its app.
    var asked: PendingApproval? { approval ?? requests.first?.approval }

    // MARK: Events

    /// Takes in an event. `asksInNotch` says where a request it brings waits for you.
    mutating func apply(_ event: AgentEvent, asksInNotch: Bool = false, now: Date = .now) {
        if let cwd = event.cwd { self.cwd = cwd }
        if let terminal = event.terminal { self.terminal = terminal }
        if let processID = event.processID { self.processID = processID }
        updatedAt = now
        requests.removeAll { $0.isSettled(by: event) }
        let isMain = event.agentID == nil

        switch event.kind {
        case .sessionStarted(let isResumed):
            turn = .none
            requests = []
            activity = nil
            glance = nil
            background = BackgroundWork()
            plan = nil
            if !isResumed { question = nil }

        case .prompted(let prompt):
            if let prompt { lastPrompt = ToolDescription.firstLine(prompt, limit: 300) }
            // A message sent while it works doesn't end the plan it's working through.
            if turn != .running { plan = nil }
            question = nil
            turn = .running
            turnStartedAt = now
            activity = "Thinking…"
            glance = AgentGlance(symbol: nil, text: "thinking")

        case .toolStarted(let call):
            // Subagents use tools after the turn has ended, too; that doesn't make it a turn again.
            if isMain { turn = .running }
            if let agentID = event.agentID {
                background.update(agentID, type: event.agentType, activity: ToolDescription.activity(tool: call.name, input: call.input))
            } else if call.name == "Agent" || call.name == "Task" {
                background.ask(call.input)
            }
            if call.goesToBackground { background.expect(call.input, isMonitor: call.name == "Monitor") }
            if AgentPlan.isPlanTool(call.name) {
                if isMain {
                    plan = AgentPlan.updating(plan, tool: call.name, input: call.input)
                    if AgentPlan.isWrapUp(call.name) { question = TurnQuestion(wrapUp: call.input) }
                }
            } else if turn == .running {
                activity = ToolDescription.activity(tool: call.name, input: call.input)
                glance = ToolDescription.glance(tool: call.name, input: call.input)
            }

        case .toolEnded:
            if isMain { turn = .running }

        case .asked(let approval):
            if isMain { turn = .running }
            requests.append(Request(approval: approval, place: asksInNotch ? .notch : .app))

        case .promptOpened:
            // Usually the prompt of a request that's already known.
            if requests.isEmpty { requests = [Request(approval: nil, place: .app)] }

        case .wentQuiet:
            // It's your turn because of a request in the notch.
            guard notchApprovals.allSatisfy({ $0.agentID != nil }) else { break }
            endTurn(turn == .finished ? .finished : .none)

        case .subagentStarted:
            if let agentID = event.agentID { background.start(agentID, type: event.agentType) }

        case .subagentStopped:
            // The session goes on with what it found, and ends its turn again after that.
            if let agentID = event.agentID, background.agents.removeValue(forKey: agentID) != nil { untoldFinish = nil }

        case .turnEnded(let tasks):
            endTurn(.finished)
            // Ending with a question isn't being done, not even once you set the question aside.
            untoldFinish = question == nil ? now : nil
            activity = nil
            glance = nil
            background.turnEnded()
            background.reconcile(stopEvent: tasks, looksUpShells: processID != nil)
            // Subagents that aren't running any more wait for nothing.
            if tasks["background_tasks"] != nil {
                requests.removeAll { request in
                    request.approval?.agentID.map { background.agents[$0] == nil } ?? false
                }
            }

        case .turnFailed:
            endTurn(.none)
            activity = "Stopped with an error"

        case .sessionCompacted, .sessionEnded, .other:
            break
        }
    }

    // MARK: Other changes

    /// The turn is over: nobody in the main conversation waits any more.
    mutating func endTurn(_ ending: Turn) {
        turn = ending
        plan = nil
        requests.removeAll { $0.approval?.agentID == nil }
    }

    /// It turns out not to be busy, though no event said so: it was interrupted, or its process is
    /// gone. False when that's no news. A request in the notch has a hook waiting for its answer, so
    /// something does go on.
    mutating func endUnannounced() -> Bool {
        guard notchApprovals.isEmpty, turn == .running || !requests.isEmpty else { return false }
        endTurn(.none)
        requests = []
        return true
    }

    /// You answered a request in the notch.
    mutating func settle(_ approvalID: UUID, activity: String) {
        requests.removeAll { $0.approval?.id == approvalID }
        self.activity = activity
    }

    /// Changes a request that waits in the notch: your answers so far, or that it can wait.
    mutating func updateRequest(_ approvalID: UUID, _ change: (inout PendingApproval) -> Void) {
        guard let index = requests.firstIndex(where: { $0.approval?.id == approvalID }), var approval = requests[index].approval else { return }
        change(&approval)
        requests[index].approval = approval
    }

    /// Nobody answers a request in the notch any more; the agent's own prompt takes over. With the
    /// turn over there's no such prompt.
    mutating func leaveToApp(_ approvalID: UUID) {
        guard let index = requests.firstIndex(where: { $0.approval?.id == approvalID }) else { return }
        if turn == .running { requests[index].place = .app } else { requests.remove(at: index) }
    }

    /// "Done" is news for a while. Then the session only waits for your next prompt.
    mutating func forgetFinish() {
        if turn == .finished { turn = .none }
    }
}

extension AgentEvent {
    /// Whether scripts may have started or ended with it, so it's worth a look at the processes.
    var changesProcesses: Bool {
        switch kind {
        // The session may have a name by its first prompt, too.
        case .prompted, .wentQuiet, .turnEnded, .turnFailed, .sessionEnded: true
        case .toolStarted(let call): call.goesToBackground
        default: false
        }
    }
}

extension AgentEvent.ToolCall {
    var goesToBackground: Bool { name == "Monitor" || input["run_in_background"] as? Bool == true }
}

private extension AgentSession.Request {
    /// Whether `event` shows that it was answered elsewhere, or that nobody waits for it any more:
    /// whoever asked went on. Other agents of the session carry on meanwhile.
    func isSettled(by event: AgentEvent) -> Bool {
        guard let approval else {
            // Nobody knows who asked, so anyone going on may be them.
            return switch event.kind {
            case .promptOpened, .other: false
            default: true
            }
        }
        guard event.agentID == approval.agentID else { return false }
        return switch event.kind {
        case .promptOpened, .wentQuiet, .other: false
        // Tools can run side by side, so another one's end says nothing about this one.
        case .toolEnded(let call):
            call.name == approval.tool
                && (call.input.isEmpty || !approval.questions.isEmpty || ToolDescription.detail(tool: call.name, input: call.input) == approval.detail)
        // One held in the notch waits its turn: its hook says itself when it's gone.
        case .asked: place == .app
        default: true
        }
    }
}
