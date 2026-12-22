import XCTest
@testable import Perch

extension AgentSession {
    /// A session with the simplest facts that make up `state`.
    init(id: String, agent: AgentKind, cwd: String, state: State, startedAt: Date, updatedAt: Date) {
        self.init(
            id: id, agent: agent, cwd: cwd,
            turn: state == .working || state == .waiting ? .running : state == .idle ? .none : .finished,
            requests: state == .waiting ? [Request(approval: nil, place: .app)] : [],
            startedAt: startedAt, updatedAt: updatedAt
        )
        if state == .background { background.shells = [.init(task: "export")] }
    }
}

/// Feeds events to a whole app, as `perch-hook` would.
@MainActor
private struct Rig {
    let app = AppModel(defaults: .forTest())
    let model: NotchModel

    init() {
        app.prefs.setupPutOff = true
        model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
    }

    func send(_ name: String, _ session: String, _ more: [String: Any] = [:]) {
        app.agents.simulate(["hook_event_name": name, "session_id": session, "cwd": "/code/\(session)"].merging(more) { $1 })
    }

    func session(_ id: String) -> AgentSession? { app.agents.sessions.first { $0.id == "claude:\(id)" } }

    /// The state of a session's part of the light.
    func light(_ id: String) -> AgentSession.State? { model.light.first { $0.id == "claude:\(id)" }?.state }

    func ask(_ session: String) {
        send("PreToolUse", session, ["tool_name": "mcp__ccd_turn__wrap_up", "tool_input": ["recap": "Done.", "ask": "Ship it?"]])
        send("Stop", session)
    }
}

/// The ways the text, the light, "+N" and the state used to contradict each other.
final class NotchSceneTests: XCTestCase {
    @MainActor
    func testDoneIsGreenWhileAnotherAsks() {
        let rig = Rig()
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.send("UserPromptSubmit", "b", ["prompt": "go"])
        rig.ask("b")
        rig.app.hud.dismiss()
        XCTAssertEqual(rig.model.scene.shown?.session.id, "claude:b", "the one that needs you")
        rig.send("Stop", "a")

        let scene = rig.model.scene
        XCTAssertEqual(scene.message?.isDone, true)
        XCTAssertEqual(scene.shown?.session.id, "claude:a")
        XCTAssertEqual(rig.light("a"), .done, "its light says the same")
        XCTAssertEqual(rig.light("b"), .waiting)
        XCTAssertEqual(scene.others, 1, "the other one still counts")
        XCTAssertTrue(scene.othersNeedYou)
        XCTAssertEqual(rig.model.sessionShown(at: 200)?.id, "claude:a")

        rig.app.hud.dismiss()
        XCTAssertEqual(rig.model.scene.shown?.state, .waiting, "then back to the one that asks")
        XCTAssertNil(rig.light("a"))
    }

    @MainActor
    func testDoneWaitsForScriptsThatEnd() {
        let rig = Rig()
        var sounds: [String] = []
        rig.app.agents.playSound = { sounds.append($0) }
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.app.agents.simulate(shells: [.init(task: "export", pid: 1)], in: "claude:a")
        rig.send("Stop", "a")
        XCTAssertNil(rig.model.scene.message, "the agent goes on when it ends")
        XCTAssertEqual(rig.model.scene.shown?.state, .background)
        XCTAssertEqual(sounds, [])

        // A server never ends, so it's done with one.
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.app.agents.simulate(shells: [.init(task: "dev server", pid: 1, ports: [3000])], in: "claude:a")
        rig.send("Stop", "a")
        XCTAssertEqual(rig.model.scene.message?.isDone, true)
        XCTAssertEqual(rig.light("a"), .done)
        XCTAssertEqual(rig.model.glanceBadge?.glance.text, "done")
        rig.app.hud.dismiss()
        XCTAssertEqual(rig.light("a"), .background)
    }

    /// Nothing announces a script's end, so "Done" may have to come from a look at the processes.
    @MainActor
    func testDoneIsSaidOncePerTurnWhateverTheScriptsDo() {
        let rig = Rig()
        var sounds = 0
        rig.app.agents.playSound = { _ in sounds += 1 }
        let script = BackgroundShells.Found(pid: 7, command: "build", age: 5)
        var server = BackgroundShells.Found(pid: 8, command: "serve", age: 5)
        func look(_ found: [BackgroundShells.Found], after seconds: TimeInterval) {
            rig.app.agents.simulate(found: found, in: "claude:a", now: .now + seconds)
        }
        func turn(with shells: [BackgroundWork.Shell]) {
            sounds = 0
            rig.send("UserPromptSubmit", "a", ["prompt": "go"])
            rig.app.agents.simulate(shells: shells, in: "claude:a")
            rig.send("Stop", "a")
            rig.app.hud.dismiss()
        }

        // It ended during the turn, which Perch only sees a moment after it.
        turn(with: [.init(task: "build", pid: 7)])
        XCTAssertEqual(sounds, 0)
        look([], after: 1)
        XCTAssertEqual(sounds, 1)
        XCTAssertEqual(rig.model.scene.message?.isDone, true)
        look([], after: 20)
        XCTAssertEqual(sounds, 1)

        // It ends later: the agent has time to go on first.
        turn(with: [.init(task: "build", pid: 7)])
        look([script], after: 1)
        look([], after: 900)
        XCTAssertEqual(sounds, 0)
        look([], after: 920)
        XCTAssertEqual(sounds, 1)

        // And when it does, that turn's end is the one that counts.
        turn(with: [.init(task: "build", pid: 7)])
        look([], after: 900)
        rig.send("PreToolUse", "a", ["tool_name": "Read", "tool_input": ["file_path": "/log"]])
        look([], after: 920)
        XCTAssertEqual(sounds, 0)
        rig.send("Stop", "a")
        XCTAssertEqual(sounds, 1)

        // A server whose port comes and goes, once told, stays told.
        turn(with: [.init(task: "serve", pid: 8)])
        look([server], after: 1)
        XCTAssertEqual(sounds, 0)
        server.ports = [3000]
        look([server], after: 20)
        XCTAssertEqual(sounds, 1)
        server.ports = []
        look([server], after: 3600)
        server.ports = [3000]
        look([server], after: 3620)
        XCTAssertEqual(sounds, 1)
    }

    /// One that started too late to be found before the turn ended.
    @MainActor
    func testDoneWaitsForAScriptOnlyTheStopEventKnows() {
        let rig = Rig()
        var sounds = 0
        rig.app.agents.playSound = { _ in sounds += 1 }
        let list = ["background_tasks": [["id": "1", "type": "shell", "status": "running", "command": "make export"]]]
        let export = BackgroundShells.Found(pid: 7, command: "make export", age: 5)
        func turn(process: Int32?) {
            sounds = 0
            rig.app.agents.dismiss("claude:a")
            rig.app.hud.dismiss()
            rig.app.agents.simulate(
                ["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"],
                environment: process.map { ["agent_pid": "\($0)"] } ?? [:]
            )
            rig.send("Stop", "a", list)
        }

        turn(process: 1)
        XCTAssertEqual(rig.session("a")?.state, .background)
        XCTAssertEqual(sounds, 0)
        rig.app.agents.simulate(found: [export], in: "claude:a", now: .now + 1)
        XCTAssertEqual(rig.session("a")?.state, .background)
        XCTAssertEqual(sounds, 0, "it still runs")

        // It ended in the meantime.
        turn(process: 1)
        rig.app.agents.simulate(found: [], in: "claude:a", now: .now + 1)
        XCTAssertEqual(rig.session("a")?.state, .done)
        XCTAssertEqual(sounds, 1)

        // Without the agent's process, nothing would ever say that it ended.
        turn(process: nil)
        XCTAssertEqual(sounds, 1)
        XCTAssertEqual(rig.model.scene.message?.isDone, true)
        XCTAssertEqual(rig.session("a")?.state, .background, "though it may still run")
    }

    @MainActor
    func testAQuestionSetAsideIsntDone() {
        let rig = Rig()
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.ask("a")
        rig.app.hud.dismiss()
        var sounds = 0
        rig.app.agents.playSound = { _ in sounds += 1 }
        rig.app.agents.dismissQuestion(of: "claude:a")
        rig.app.agents.simulate(found: [], in: "claude:a", now: .now + 20)
        XCTAssertEqual(sounds, 0)
        XCTAssertNil(rig.model.scene.message)
    }

    @MainActor
    func testAFinishedMessageOutlivesItsSession() {
        let rig = Rig()
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.send("Stop", "a")
        rig.send("SessionEnd", "a")
        XCTAssertEqual(rig.model.scene.message?.isDone, true)
        XCTAssertNil(rig.model.scene.shown)
        XCTAssertEqual(rig.light("a"), .done)
    }

    @MainActor
    func testWithoutPlaceForBadgesTheyKeepNothingWaiting() {
        let rig = Rig()
        rig.app.hud.canShow = { $0.message != nil }
        rig.send("UserPromptSubmit", "b", ["prompt": "go"])
        rig.ask("b")
        XCTAssertNil(rig.app.hud.news)
        rig.send("UserPromptSubmit", "a", ["prompt": "go"])
        rig.send("Stop", "a")
        XCTAssertEqual(rig.app.hud.current?.isDone, true)
    }

    /// Any events in any order: what the notch shows agrees with itself and with the sessions.
    @MainActor
    func testNoOrderOfEventsContradictsItself() {
        var random = Random(seed: 7)
        for run in 0..<60 {
            let rig = Rig()
            rig.app.prefs.agentDisplay = AgentDisplay.allCases[run % 3]
            rig.app.prefs.agentShowsFinished = run % 4 != 0
            rig.app.prefs.agentApprovalsInNotch = run % 5 != 0
            for step in 0..<120 {
                let id = ["a", "b", "c", "d"].randomElement(using: &random)!
                let agent: [String: Any] = Bool.random(using: &random) ? ["agent_id": "x", "agent_type": "Explore"] : [:]
                let tool: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": "make"]]
                switch Int.random(in: 0..<16, using: &random) {
                case 0: rig.send("SessionStart", id, ["source": ["startup", "resume", "compact"].randomElement(using: &random)!])
                case 1, 2: rig.send("UserPromptSubmit", id, ["prompt": "go"])
                case 3: rig.send("PreToolUse", id, tool.merging(agent) { $1 })
                case 4: rig.send("PostToolUse", id, tool.merging(agent) { $1 })
                case 5: rig.send("PermissionRequest", id, tool.merging(agent) { $1 })
                case 6: rig.send("Notification", id, ["notification_type": Bool.random(using: &random) ? "permission_prompt" : "idle_prompt"])
                case 7: rig.send("SubagentStart", id, ["agent_id": "x", "agent_type": "Explore"])
                case 8: rig.send("SubagentStop", id, ["agent_id": "x"])
                case 9: rig.send("StopFailure", id)
                case 10: rig.ask(id)
                case 11: rig.send("SessionEnd", id)
                case 12: rig.app.agents.decide("claude:\(id)", allow: Bool.random(using: &random))
                case 13: rig.app.agents.dismissQuestion(of: "claude:\(id)")
                case 14: rig.app.agents.simulate(shells: Bool.random(using: &random) ? [.init(task: "export", pid: 1)] : [], in: "claude:\(id)")
                default: rig.send("Stop", id)
                }
                check(rig, "run \(run), step \(step)")
            }
        }
    }

    @MainActor
    private func check(_ rig: Rig, _ place: String, line: UInt = #line) {
        let scene = rig.model.scene
        let sessions = rig.app.agents.sessions
        let active = rig.app.agents.activeSessions
        if let shown = scene.shown {
            XCTAssertEqual(rig.model.glanceBadge?.state, shown.state, place, line: line)
            XCTAssertEqual(scene.light.first { $0.id == shown.session.id }?.state, shown.state == .idle ? nil : shown.state, place, line: line)
            // The one place where they differ: done, with a server or script still running.
            if shown.state != shown.session.state {
                XCTAssertTrue(shown.state == .done && shown.session.state == .background, place, line: line)
            }
            XCTAssertFalse(shown.state == .done && shown.session.turn != .finished, place, line: line)
        }
        let shownID = scene.shown?.session.id
        XCTAssertEqual(scene.others, active.filter { $0.id != shownID }.count, place, line: line)
        XCTAssertEqual(scene.othersNeedYou, active.contains { $0.id != shownID && $0.state == .waiting }, place, line: line)
        for part in scene.light where part.id != shownID && !(scene.message?.isDone ?? false) {
            XCTAssertEqual(sessions.first { $0.id == part.id }?.state, part.state, place, line: line)
        }
        XCTAssertEqual(Set(scene.light.map(\.id)).count, scene.light.count, place, line: line)
        for session in sessions {
            XCTAssertEqual(session.state == .waiting, !session.requests.isEmpty || (session.turn != .running && session.question != nil), place, line: line)
        }
        if rig.app.prefs.agentDisplay == .always, let waiting = active.first(where: { $0.state == .waiting }), scene.message == nil {
            XCTAssertEqual(scene.shown?.state == .waiting || rig.app.hud.news != nil, true, "\(place): \(waiting.id) is forgotten", line: line)
        }
    }
}

/// Who waits for you, and what ends it.
final class SessionStateTests: XCTestCase {
    private func session(_ events: [(String, [String: Any])], asksInNotch: Bool = false) -> AgentSession {
        var session = AgentSession(id: "claude:a", agent: .claude, cwd: "/a")
        for (name, more) in events {
            let event = ClaudeEvent.read(["hook_event_name": name, "session_id": "a"].merging(more) { $1 })!
            session.apply(event, asksInNotch: asksInNotch)
        }
        return session
    }

    private let bash: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": "make"]]
    private var subagentsRead: [String: Any] { ["tool_name": "Read", "tool_input": ["file_path": "/f"], "agent_id": "x", "agent_type": "Explore"] }

    func testASubagentGoingOnDoesNotAnswerForTheMainOne() {
        for inNotch in [true, false] {
            var events = [("UserPromptSubmit", ["prompt": "go"]), ("PermissionRequest", bash), ("PreToolUse", subagentsRead), ("PostToolUse", subagentsRead)]
            XCTAssertEqual(session(events, asksInNotch: inNotch).state, .waiting)
            events.append(("PostToolUse", bash))
            XCTAssertEqual(session(events, asksInNotch: inNotch).state, .working)
        }
    }

    func testEachAskerWaitsForItsOwnAnswer() {
        let asks = bash.merging(["agent_id": "x"]) { $1 }
        var events = [("UserPromptSubmit", ["prompt": "go"]), ("PermissionRequest", bash), ("PermissionRequest", asks)]
        XCTAssertEqual(session(events, asksInNotch: true).notchApprovals.count, 2)
        events.append(("PostToolUse", asks))
        XCTAssertEqual(session(events, asksInNotch: true).notchApprovals.map(\.agentID), [nil])
    }

    func testAPromptNobodyKnowsTheAskerOfEndsWithAnyEvent() {
        let events = [("UserPromptSubmit", ["prompt": "go"] as [String: Any]), ("Notification", ["notification_type": "permission_prompt"])]
        XCTAssertEqual(session(events).state, .waiting)
        XCTAssertEqual(session(events + [("PostToolUse", bash)]).state, .working)
    }

    func testARequestLeftToTheAppStillWaits() throws {
        var asked = session([("UserPromptSubmit", ["prompt": "go"]), ("PermissionRequest", bash)], asksInNotch: true)
        let approval = try XCTUnwrap(asked.approval)
        asked.leaveToApp(approval.id)
        XCTAssertNil(asked.approval)
        XCTAssertEqual(asked.state, .waiting, "its own prompt is open")
        XCTAssertEqual(asked.statusText, "Needs approval · Bash")
        XCTAssertTrue(asked.endUnannounced())
        XCTAssertEqual(asked.state, .idle)
    }

    func testAnEventWithoutASessionIsNone() {
        XCTAssertNil(ClaudeEvent.read(["hook_event_name": "Stop"]))
        XCTAssertNil(ClaudeEvent.read(["session_id": "a"]))
    }
}

/// One at a time, by what matters most.
final class NewsQueueTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }

    private func news(_ rank: News.Rank, _ id: String, seconds: Double = 8) -> News {
        let state: AgentSession.State = switch rank {
        case .needsYou: .waiting
        case .finished: .done
        default: .working
        }
        return News(rank: rank, session: AgentSession(id: id, agent: .claude, cwd: "/a", state: state, startedAt: .now, updatedAt: .now), seconds: seconds)
    }

    func testAStartDoesNotCutAnAskShort() {
        var queue = NewsQueue()
        queue.add(news(.needsYou, "a"), now: at(0))
        queue.add(news(.update, "b"), now: at(1.4))
        XCTAssertEqual(queue.current?.subject?.id, "a")
        queue.advance(now: at(7.9))
        XCTAssertEqual(queue.current?.subject?.id, "a", "nor hurry it")
        queue.advance(now: at(8))
        XCTAssertEqual(queue.current?.subject?.id, "b")
    }

    func testFinishesComeOneAfterTheOther() {
        var queue = NewsQueue()
        queue.add(news(.finished, "a"), now: at(0))
        queue.add(news(.finished, "b"), now: at(1))
        XCTAssertEqual(queue.current?.subject?.id, "a")
        XCTAssertEqual(queue.nextChange, at(NewsQueue.atLeast), "long enough to read it")
        queue.advance(now: at(NewsQueue.atLeast))
        XCTAssertEqual(queue.current?.subject?.id, "b")
        XCTAssertEqual(queue.nextChange, at(NewsQueue.atLeast + 8), "nobody waits any more")
    }

    func testWhatIsCutShortComesBackForTheRest() {
        var queue = NewsQueue()
        queue.add(news(.finished, "a"), now: at(0))
        queue.add(news(.needsYou, "b"), now: at(1))
        XCTAssertEqual(queue.current?.subject?.id, "b", "it matters more")
        queue.advance(now: at(4.5))
        XCTAssertEqual(queue.current?.subject?.id, "a")
        XCTAssertEqual(queue.nextChange, at(11.5), "7 of its 8 seconds were left")
        queue.advance(now: at(11.5))
        XCTAssertTrue(queue.isEmpty)
        XCTAssertNil(queue.nextChange)
    }

    func testOnlyWhatIsStillTrueShows() {
        var queue = NewsQueue()
        queue.add(news(.needsYou, "a"), now: at(0))
        queue.add(news(.finished, "b"), now: at(0))
        let working = AgentSession(id: "a", agent: .claude, cwd: "/a", state: .working, startedAt: .now, updatedAt: .now)
        queue.sessionChanged("a", to: working, now: at(1))
        XCTAssertEqual(queue.current?.subject?.id, "b", "a was answered")
        queue.sessionChanged("b", to: nil, now: at(2))
        XCTAssertNil(queue.current, "nothing to show it with")
    }

    func testOldNewsIsNone() {
        var queue = NewsQueue()
        queue.add(News(message: .done("kept"), seconds: 40, isKept: true), now: at(0))
        queue.add(news(.finished, "a"), now: at(1))
        queue.add(news(.needsYou, "b"), now: at(1))
        queue.advance(now: at(40))
        XCTAssertEqual(queue.current?.subject?.id, "b", "an ask doesn't age")
        queue.advance(now: at(48))
        XCTAssertNil(queue.current)
    }

    /// Whatever comes in, it always gets to the end, and nothing is up for longer than its time.
    func testItNeverGetsStuck() {
        var random = Random(seed: 3)
        for _ in 0..<300 {
            var queue = NewsQueue()
            var now = 0.0
            for _ in 0..<40 {
                now += Double.random(in: 0...4, using: &random)
                queue.advance(now: at(now))
                let rank = News.Rank.allCases.randomElement(using: &random)!
                if rank == .message {
                    queue.add(News(message: .done("m"), seconds: 1.5, isKept: Bool.random(using: &random)), now: at(now))
                } else {
                    queue.add(news(rank, ["a", "b", "c"].randomElement(using: &random)!), now: at(now))
                }
                XCTAssertNotNil(queue.current)
                XCTAssertGreaterThan(queue.nextChange!, at(now))
            }
            var steps = 0
            while let next = queue.nextChange, steps < 100 {
                queue.advance(now: next)
                steps += 1
            }
            XCTAssertLessThan(steps, 20)
            XCTAssertTrue(queue.isEmpty)
        }
    }
}

/// The same numbers every time, so a failure can be looked into.
private struct Random: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
