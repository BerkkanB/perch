import Carbon.HIToolbox
import XCTest
@testable import Perch

final class ClaudeSettingsTests: XCTestCase {
    private let helper = "/Users/me/.perch/bin/perch-hook"

    func testConnectAddsEveryEventAndTheStatusLine() {
        let settings = ClaudeCodeIntegration.addingPerch(to: ["theme": "dark"], helperPath: helper)
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in ClaudeCodeIntegration.toolEvents + ClaudeCodeIntegration.otherEvents {
            XCTAssertNotNil(hooks[event], event)
        }
        let permission = (hooks["PermissionRequest"] as? [[String: Any]])?.first
        XCTAssertEqual(permission?["matcher"] as? String, "*")
        let handler = (permission?["hooks"] as? [[String: Any]])?.first
        XCTAssertEqual(handler?["command"] as? String, "'\(helper)' claude")
        XCTAssertEqual(handler?["timeout"] as? Int, 600)
        XCTAssertEqual(ClaudeCodeIntegration.statusLineCommand(in: settings), "'\(helper)' statusline")
        XCTAssertEqual(settings["theme"] as? String, "dark")
        XCTAssertTrue(ClaudeCodeIntegration.containsPerch(settings))
    }

    func testConnectKeepsTheUsersOwnHooksAndDoesNotDuplicate() {
        let own: [String: Any] = ["hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "./guard.sh"]]]]]]
        let once = ClaudeCodeIntegration.addingPerch(to: own, helperPath: helper)
        let twice = ClaudeCodeIntegration.addingPerch(to: once, helperPath: helper)
        let groups = (twice["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
        XCTAssertEqual(groups.count, 2, "the user's group plus one of Perch's")
        XCTAssertEqual(groups.first?["matcher"] as? String, "Bash")
    }

    func testDisconnectRemovesOnlyPerchAndRestoresTheStatusLine() {
        let own: [String: Any] = [
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
            "statusLine": ["type": "command", "command": "~/bin/line.sh"],
        ]
        let connected = ClaudeCodeIntegration.addingPerch(to: own, helperPath: helper)
        let restored = ClaudeCodeIntegration.removingPerch(from: connected, restoringStatusLine: "~/bin/line.sh")
        XCTAssertFalse(ClaudeCodeIntegration.containsPerch(restored))
        let stop = (restored["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
        XCTAssertEqual(stop?.count, 1)
        XCTAssertNil((restored["hooks"] as? [String: Any])?["PreToolUse"])
        XCTAssertEqual(ClaudeCodeIntegration.statusLineCommand(in: restored), "~/bin/line.sh")
    }

    func testDisconnectWithoutAnEarlierStatusLineRemovesIt() {
        let connected = ClaudeCodeIntegration.addingPerch(to: [:], helperPath: helper)
        let cleaned = ClaudeCodeIntegration.removingPerch(from: connected, restoringStatusLine: nil)
        XCTAssertNil(cleaned["statusLine"])
        XCTAssertNil(cleaned["hooks"])
    }
}

final class AgentEventTests: XCTestCase {
    func testToolDescriptions() {
        XCTAssertEqual(ToolDescription.activity(tool: "Write", input: ["file_path": "/src/middleware.ts"]), "Writing middleware.ts")
        XCTAssertEqual(ToolDescription.activity(tool: "Bash", input: ["command": "npm test\necho done"]), "Running npm test")
        XCTAssertEqual(ToolDescription.activity(tool: "WebFetch", input: ["url": "https://example.com/a"]), "Fetching example.com")
        XCTAssertEqual(ToolDescription.activity(tool: "mcp__github__create_issue", input: [:]), "Using issue")
        XCTAssertEqual(ToolDescription.detail(tool: "Bash", input: ["command": "rm -rf build"]), "rm -rf build")
    }

    func testGlances() {
        XCTAssertEqual(ToolDescription.glance(tool: "Edit", input: ["file_path": "/a/middleware.ts"]), AgentGlance(symbol: "pencil", text: "middleware.ts"))
        XCTAssertEqual(ToolDescription.glance(tool: "Bash", input: ["command": "npm run dev"]), AgentGlance(symbol: "terminal", text: "npm run dev"))
        XCTAssertEqual(ToolDescription.glance(tool: "WebFetch", input: ["url": "https://docs.swift.org/x"]).text, "docs.swift.org")
    }

    func testUsageFromStatusLine() throws {
        let payload: [String: Any] = ["rate_limits": [
            "five_hour": ["used_percentage": 11.4, "resets_at": 1_800_000_000],
            "seven_day": ["used_percentage": 2, "resets_at": 1_800_500_000],
        ]]
        let usage = try XCTUnwrap(AgentUsage(statusLine: payload))
        XCTAssertEqual(usage.fiveHour?.usedPercent ?? 0, 11.4, accuracy: 0.001)
        XCTAssertEqual(usage.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1_800_500_000))
        XCTAssertNil(AgentUsage(statusLine: ["model": ["display_name": "Opus"]]))
    }

    @MainActor
    func testSessionLifecycle() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        let env = ["__CFBundleIdentifier": "com.mitchellh.ghostty"]

        center.simulate(["hook_event_name": "SessionStart", "session_id": "a", "cwd": "/code/api"], environment: env)
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the auth bug in middleware"])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/api/middleware.ts"]])

        var session = try XCTUnwrap(center.sessions.first)
        XCTAssertEqual(session.project, "api")
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.statusText, "Writing middleware.ts")
        XCTAssertEqual(session.lastPrompt, "fix the auth bug in middleware")
        XCTAssertEqual(session.terminal?.bundleID, "com.mitchellh.ghostty")

        // A second session's event is the latest, so it comes first.
        center.simulate(["hook_event_name": "Stop", "session_id": "b", "cwd": "/code/web"])
        XCTAssertEqual(center.sessions.map(\.project), ["web", "api"])

        // A permission request waits, and moves its session to the top.
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "b", "tool_name": "Bash", "tool_input": ["command": "npm install lodash"]])
        XCTAssertEqual(center.pendingApproval?.project, "web")
        XCTAssertEqual(center.pendingApproval?.approval?.detail, "npm install lodash")

        // The next event for that session means it was answered elsewhere.
        center.simulate(["hook_event_name": "PostToolUse", "session_id": "b", "tool_name": "Bash"])
        XCTAssertNil(center.pendingApproval)

        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        session = try XCTUnwrap(center.sessions.first { $0.project == "api" })
        XCTAssertEqual(session.state, .done)

        center.simulate(["hook_event_name": "SessionEnd", "session_id": "a"])
        XCTAssertEqual(center.sessions.map(\.project), ["web"])
    }

    @MainActor
    func testTwoWorkingSessionsKeepTheirOrderAndBothUpdate() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "one", "cwd": "/code/app", "prompt": "add login tests"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "two", "cwd": "/code/app", "prompt": "fix flaky build"])
        for step in 0..<6 {
            let id = step.isMultiple(of: 2) ? "one" : "two"
            center.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "Read", "tool_input": ["file_path": "/f\(step).swift"]])
            XCTAssertEqual(center.sessions.map(\.id), ["claude:two", "claude:one"], "within 10 s, carrying on doesn't move a session")
        }
        XCTAssertEqual(center.sessions[0].glance?.text, "f5.swift")
        XCTAssertEqual(center.sessions[1].glance?.text, "f4.swift")

        // A change of state moves it at once: here, asking for permission.
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "one", "tool_name": "Bash"])
        XCTAssertEqual(center.sessions.first?.id, "claude:one")

        let names = center.displayNames
        XCTAssertEqual(names["claude:one"], "app · add login tests")
        XCTAssertEqual(names["claude:two"], "app · fix flaky build")
    }

    func testASessionMovesUpAtMostEveryTenSecondsUnlessItsStateChanges() {
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(AgentCenter.orderedAt(after: start, stateChanged: false, now: start + 9), start)
        XCTAssertEqual(AgentCenter.orderedAt(after: start, stateChanged: false, now: start + 10), start + 10)
        XCTAssertEqual(AgentCenter.orderedAt(after: start, stateChanged: true, now: start + 1), start + 1)
    }

    @MainActor
    func testDecidingAnswersAndClears() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        let id = try XCTUnwrap(center.pendingApproval?.id)
        center.decide(id, allow: true)
        XCTAssertNil(center.pendingApproval)
        XCTAssertEqual(center.sessions.first?.state, .working)
    }

    /// A second click on Allow, with the next request already in the first one's place.
    @MainActor
    func testAnAnswerIsOnlyForTheRequestItWasGivenTo() throws {
        let center = AgentCenter(prefs: Preferences(defaults: .forTest()), hud: HUDCenter())
        for (agent, command) in [("x", "ls"), ("y", "rm -rf build")] {
            center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "agent_id": agent, "tool_name": "Bash", "tool_input": ["command": command]])
        }
        let first = try XCTUnwrap(center.pendingApproval?.approval)
        XCTAssertEqual(first.detail, "ls")
        center.decide("claude:a", request: first.id, allow: true)
        let second = try XCTUnwrap(center.pendingApproval?.approval)
        XCTAssertEqual(second.detail, "rm -rf build")

        center.decide("claude:a", request: first.id, allow: true)
        center.answerLater("claude:a", request: first.id)
        center.answer("claude:a", request: first.id, selections: [:])
        XCTAssertEqual(center.pendingApproval?.approval, second, "nothing meant for the first reaches it")
        center.decide("claude:a", request: second.id, allow: false)
        XCTAssertNil(center.pendingApproval)
    }

    @MainActor
    func testApprovalsStayInTheAgentsAppWhileItIsInFront() throws {
        let defaults = UserDefaults.forTest()
        let prefs = Preferences(defaults: defaults)
        let center = AgentCenter(prefs: prefs, hud: HUDCenter())
        var frontmost = "com.mitchellh.ghostty"
        center.frontmostBundleID = { frontmost }
        let request: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash", "tool_input": ["command": "ls"]]
        let ghostty = ["TERM_PROGRAM": "ghostty"]

        XCTAssertFalse(prefs.agentApprovalsSkipWhenInFront, "off unless you turn it on")
        prefs.agentApprovalsSkipWhenInFront = true
        center.simulate(request, environment: ghostty)
        XCTAssertNil(center.pendingApproval)
        XCTAssertEqual(center.sessions.first?.state, .waiting)

        frontmost = "com.apple.Safari"
        center.simulate(request, environment: ghostty)
        XCTAssertNotNil(center.pendingApproval)

        center.dismiss("claude:a")
        frontmost = "com.mitchellh.ghostty"
        prefs.agentApprovalsSkipWhenInFront = false
        center.simulate(request, environment: ghostty)
        XCTAssertNotNil(center.pendingApproval)
    }

    func testLongCommandsKeepEveryLine() {
        let command = "git add -A &&\n  git commit -m 'Release 2.0' &&\n  git push origin main"
        XCTAssertEqual(ToolDescription.detail(tool: "Bash", input: ["command": command + "\n"]), command)
        XCTAssertEqual(PendingApproval(tool: "Bash", input: ["command": "ls", "description": "List files"]).summary, "List files")
        XCTAssertEqual(ToolDescription.detail(tool: "Tool", input: [:]), "")
    }

    @MainActor
    func testPromptTagsDropTrailingPunctuation() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "one", "cwd": "/code/app", "prompt": "commit to main, then push"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "two", "cwd": "/code/app", "prompt": "fix it."])
        XCTAssertEqual(center.displayNames["claude:one"], "app · commit to main")
        XCTAssertEqual(center.displayNames["claude:two"], "app · fix it")
    }
}

final class BackgroundWorkTests: XCTestCase {
    @MainActor
    private func makeCenter(hud: HUDCenter? = nil) throws -> AgentCenter {
        let defaults = UserDefaults.forTest()
        return AgentCenter(prefs: Preferences(defaults: defaults), hud: hud ?? HUDCenter())
    }

    @MainActor
    func testSubagentsOutliveTheTurn() throws {
        let hud = HUDCenter()
        let center = try makeCenter(hud: hud)
        func send(_ name: String, _ more: [String: Any] = [:]) {
            center.simulate(["hook_event_name": name, "session_id": "a", "cwd": "/code/api"].merging(more) { $1 })
        }
        var state: AgentSession.State? { center.sessions.first?.state }

        send("UserPromptSubmit", ["prompt": "go"])
        send("SubagentStart", ["agent_id": "x", "agent_type": "Explore"])
        send("SubagentStart", ["agent_id": "y", "agent_type": "Plan"])
        XCTAssertEqual(state, .working)
        send("Stop")
        XCTAssertEqual(state, .background)
        XCTAssertNil(hud.current, "not done while its agents run")
        XCTAssertEqual(center.sessions.first?.badgeGlance.text, "2 agents")
        XCTAssertEqual(center.activeSessions.count, 1)

        send("PreToolUse", ["agent_id": "x", "tool_name": "Read", "tool_input": ["file_path": "/a"]])
        send("PostToolUse", ["agent_id": "x", "tool_name": "Read"])
        XCTAssertEqual(state, .background, "a subagent's tools don't start a turn")

        send("SubagentStop", ["agent_id": "x"])
        send("SubagentStop", ["agent_id": "x"])
        XCTAssertEqual(center.sessions.first?.statusText, "In the background: Plan")
        send("SubagentStop", ["agent_id": "y"])
        XCTAssertEqual(state, .done)
        XCTAssertTrue(center.activeSessions.isEmpty)

        send("PreToolUse", ["tool_name": "Read", "tool_input": ["file_path": "/a"]])
        XCTAssertEqual(state, .working, "the main conversation picked up again")
    }

    @MainActor
    func testASubagentsRequestWaitsWhileOthersCarryOn() throws {
        let center = try makeCenter()
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "agent_id": "x", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "agent_id": "y", "tool_name": "Read"])
        let id = try XCTUnwrap(center.pendingApproval?.id)
        XCTAssertEqual(center.sessions.first?.state, .waiting)
        center.decide(id, allow: true)
        XCTAssertEqual(center.sessions.first?.state, .background, "the turn was already over")
    }

    func testStopListsWhatStillRuns() throws {
        var work = BackgroundWork()
        work.update("1", type: "Explore", activity: "Reading a.md")
        work.start("gone", type: "Plan")
        work.reconcile(stopEvent: [:])
        XCTAssertEqual(work.agents.count, 2, "older versions don't say what's left")

        work.reconcile(stopEvent: ["background_tasks": [
            ["id": "1", "type": "subagent", "status": "running", "description": "Check the docs", "agent_type": "Explore"],
            ["id": "2", "type": "subagent", "status": "completed"],
            ["id": "3", "type": "shell", "status": "running", "command": "npm run dev"],
            ["id": "4", "type": "monitor", "status": "running"],
        ]])
        XCTAssertEqual(work.subagents.map(\.task), ["Check the docs"])
        XCTAssertEqual(work.subagents.first?.activity, "Reading a.md")
        XCTAssertEqual(work.summary, "In the background: 1 agent, 2 scripts")
    }

    func testAListedScriptStaysUntilALookAtTheProcesses() {
        let setup = "/bin/zsh -c source /u/.claude/shell-snapshots/snapshot-zsh-1.sh && eval "
        let export = BackgroundShells.Found(pid: 5, command: setup + "'make export' < /dev/null", age: 30)
        let list: [String: Any] = ["background_tasks": [
            ["id": "1", "type": "shell", "status": "running", "command": "make export"],
            ["id": "2", "type": "shell", "status": "running", "command": "make 'the site'", "description": "Build the site"],
        ]]
        var work = BackgroundWork()
        work.expect(["command": "make export"])
        work.update(shells: [export], isTurnOver: false, lookedAt: .now)
        work.reconcile(stopEvent: list, looksUpShells: true)
        XCTAssertEqual(work.shells.map(\.pid), [5, nil], "one is known already")
        XCTAssertEqual(work.shells.last?.task, "Build the site")
        XCTAssertTrue(work.shells.allSatisfy(\.isAwaited))

        work.update(shells: [export], isTurnOver: true, lookedAt: .now - 1)
        XCTAssertEqual(work.shells.count, 2, "a look from before it was listed says nothing about it")
        let site = BackgroundShells.Found(pid: 6, command: setup + "'make '\"'\"'the site'\"'\"'' < /dev/null", age: 2)
        work.update(shells: [export, site], isTurnOver: true, lookedAt: .now + 1)
        XCTAssertEqual(work.shells.map(\.pid), [5, 6])
        XCTAssertEqual(work.shells.last?.task, "Build the site")

        // Twice the same command is two scripts.
        work.update(shells: [export], isTurnOver: true, lookedAt: .now + 1)
        let twice = ["id": "3", "type": "shell", "status": "running", "command": "make export"]
        work.reconcile(stopEvent: ["background_tasks": [twice, twice]], looksUpShells: true)
        XCTAssertEqual(work.shells.map(\.pid), [5, nil])
    }

    func testASubagentIsNamedAfterWhatItWasAskedToDo() {
        var work = BackgroundWork()
        work.ask(["description": "Find the bug", "subagent_type": "Explore"])
        work.ask(["description": "Plan the fix", "subagent_type": "Plan"])
        work.start("p", type: "Plan")
        work.start("e", type: "Explore")
        work.start("e2", type: "Explore")
        XCTAssertEqual(work.agents["p"]?.task, "Plan the fix")
        XCTAssertEqual(work.agents["e"]?.task, "Find the bug")
        XCTAssertEqual(work.agents["e2"]?.task, "Explore")
    }

    func testDetailsListAgentsThenStepsUpToALimit() {
        var session = AgentSession(id: "s", agent: .claude, cwd: "/a", state: .working, startedAt: .now, updatedAt: .now)
        XCTAssertEqual(SessionDetails.rows(for: session), [.note(symbol: "person.2", text: "Nothing in the background")])
        session.activity = "Running npm test"
        XCTAssertEqual(SessionDetails.rows(for: session).first, .note(symbol: "bolt.fill", text: "Now: Running npm test"))
        session.activity = nil
        session.background.start("x", type: "Plan")
        let done = AgentPlan.Step(text: "done", state: .completed)
        let next = AgentPlan.Step(text: "next", state: .pending)
        session.plan = AgentPlan(intro: nil, steps: Array(repeating: done, count: 4) + Array(repeating: next, count: 4))
        let rows = SessionDetails.rows(for: session)
        XCTAssertEqual(rows.count, 1 + SessionDetails.maxSteps)
        XCTAssertEqual(rows.filter { $0 == .step(next) }.count, 4, "finished steps make room first")
    }

    func testBackgroundShellsAreCountedOnceUnderTheirAgent() {
        let processes = """
          10     1 1-02:00:00  90000 claude
          11    10    02:43:50   2000 /bin/zsh -c source /u/.claude/shell-snapshots/snapshot-zsh-1.sh && eval 'npm run dev' < /dev/null
          12    11       00:09 200000 /bin/zsh -c source /u/.claude/shell-snapshots/snapshot-zsh-1.sh
          13    10       00:10   5000 node mcp-server
          14    13       00:08   1000 /bin/zsh -c source /u/.claude/shell-snapshots/snapshot-zsh-2.sh && eval 'tail -f log'
          15    10       00:01   1000 /bin/zsh -c source /u/.claude/shell-snapshots/snapshot-zsh-3.sh && '/u/.perch/bin/perch-hook' claude
          20     1       05:00  90000 claude
          40     1       50:00 900000 /usr/local/bin/node /code/web/next dev
          41     1       50:00   9000 /usr/sbin/other
        """
        let table = BackgroundShells.Table(processes)
        let found = table.shells(under: [10, 20, 30])
        XCTAssertEqual(found[10]?.first?.tree, [11, 12])
        XCTAssertEqual(found[10]?.first?.memory, 210_000_000, "with what runs inside it, to 10 MB")

        XCTAssertTrue(table.leftovers(known: [:]).isEmpty)
        let left = table.leftovers(known: [40: "/usr/local/bin/node /code/web/next dev", 41: "something else before"])
        XCTAssertEqual(left.map(\.title), ["node /code/web/next dev"], "seen under an agent before, and the same process still")
        XCTAssertEqual(found[10]?.map(\.pid), [11, 14])
        XCTAssertEqual(found[10]?.first?.title, "npm run dev")
        XCTAssertEqual(found[10]?.first?.age, 2 * 3600 + 43 * 60 + 50)
        XCTAssertEqual(found[20], [])
        XCTAssertNil(found[30], "gone")
        XCTAssertEqual(BackgroundShells.seconds("1-02:00:00"), 93_600)
    }

    func testPortsAreReadPerProcess() {
        XCTAssertEqual(BackgroundShells.ports(in: "p12\nf21\nn*:3000\nf22\nn[::1]:3000\nn127.0.0.1:9229\np40\nn*:80\n"), [12: [3000, 9229], 40: [80]])
    }

    /// A real script: a shell, with a child that ignores being asked to stop.
    func testStoppingAScriptEndsEverythingItStarted() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "/bin/sh -c 'trap \"\" TERM; while :; do sleep 1; done' & /usr/bin/nc -l 127.0.0.1 48123; wait"]
        try process.run()
        try await Task.sleep(for: .seconds(1))
        let pid = process.processIdentifier

        let before = await BackgroundShells.table()
        let script = try XCTUnwrap(before?.found(pid))
        XCTAssertGreaterThanOrEqual(script.tree.count, 3)
        let ports = await BackgroundShells.ports(of: script.tree)
        XCTAssertEqual(ports.values.reduce(into: Set()) { $0.formUnion($1) }, [48123])

        await BackgroundShells.stop(pid, command: "another command")
        XCTAssertTrue(process.isRunning, "not when the number belongs to something else by now")
        await BackgroundShells.stop(pid, command: script.command)
        try await Task.sleep(for: .milliseconds(300))
        let after = await BackgroundShells.table()
        for pid in script.tree { XCTAssertNil(after?.found(pid), "\(pid)") }
    }

    @MainActor
    func testOnlyWorkThatEndsCounts() throws {
        let center = try makeCenter()
        func set(_ shell: BackgroundWork.Shell?) { center.simulate(shells: shell.map { [$0] } ?? [], in: "claude:a") }
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        XCTAssertTrue(center.isGettingWorkDone)
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertFalse(center.isGettingWorkDone)
        set(.init(task: "export"))
        XCTAssertTrue(center.isGettingWorkDone)
        set(.init(task: "server", ports: [3000]))
        XCTAssertFalse(center.isGettingWorkDone)
        set(.init(task: "log", isMonitor: true))
        XCTAssertFalse(center.isGettingWorkDone)
        set(nil)
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        XCTAssertFalse(center.isGettingWorkDone, "it can't go on without you")
    }

    @MainActor
    func testWhatCountsAsWorkIsYourChoice() throws {
        let prefs = Preferences(defaults: UserDefaults.forTest())
        let center = AgentCenter(prefs: prefs, hud: HUDCenter())
        center.simulate(["hook_event_name": "Stop", "session_id": "a", "cwd": "/code/api"])
        center.simulate(shells: [.init(task: "server", ports: [3000])], in: "claude:a")
        XCTAssertNil(center.namesAtWork)
        prefs.awakeForServers = true
        XCTAssertEqual(center.namesAtWork, "api (1 script)")
        center.simulate(shells: [.init(task: "export")], in: "claude:a")
        prefs.awakeForScripts = false
        XCTAssertFalse(center.isGettingWorkDone)
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash"])
        prefs.awakeForWaiting = true
        XCTAssertEqual(center.namesAtWork, "api (waiting for you)")
    }

    @MainActor
    func testARequestPutOffWaitsWithoutOpeningTheNotch() throws {
        let center = try makeCenter()
        let request: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash", "tool_input": ["command": "ls"]]
        center.simulate(request)
        XCTAssertNotNil(center.openingApproval)
        center.answerLater("claude:a")
        XCTAssertNil(center.openingApproval)
        XCTAssertNotNil(center.pendingApproval, "still there to answer")
        center.simulate(request)
        XCTAssertNotNil(center.openingApproval, "a new request opens it again")
        center.decide("claude:a", allow: true)
        XCTAssertNil(center.openingApproval)
        XCTAssertNotNil(center.pendingApproval, "and the one put off still waits")
    }

    @MainActor
    func testSoundsTellNeedingYouFromBeingDone() throws {
        let center = try makeCenter()
        var played: [String] = []
        var front: String?
        center.playSound = { played.append($0) }
        center.frontmostBundleID = { front }
        let ghostty = ["__CFBundleIdentifier": "com.mitchellh.ghostty"]
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash"], environment: ghostty)
        center.simulate(["hook_event_name": "Notification", "session_id": "a", "notification_type": "permission_prompt"])
        XCTAssertEqual(played, ["Funk"], "once per request")
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(played, ["Funk", "Glass"])
        front = "com.mitchellh.ghostty"
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(played.count, 2, "you're looking at it")
    }

    @MainActor
    func testASessionGoesByItsOwnName() throws {
        let center = try makeCenter()
        center.simulate(["hook_event_name": "Stop", "session_id": "a", "cwd": "/code/api"])
        XCTAssertEqual(center.displayNames["claude:a"], "api")
        center.simulate(title: "Fix the login", shells: [], in: "claude:a")
        XCTAssertEqual(center.displayNames["claude:a"], "Fix the login")
    }

    func testATitleSkipsTheSetupAroundACommand() {
        func title(_ command: String) -> String {
            BackgroundShells.Found(pid: 1, command: "/bin/zsh -c source x && eval '\(command)' < /dev/null && pwd -P", age: 0).title
        }
        XCTAssertEqual(title(#"cd /tmp/v7 && G=/a/b.py; U=$(cat x.txt); END=2026; \\012python3 $G export --all"#), "python3 $G export --all")
        XCTAssertEqual(title(#"echo '"'"'hi'"'"'"#), "echo 'hi'")
        XCTAssertEqual(title("cd /tmp"), "cd /tmp")
    }

    func testDuringATurnOnlyBackgroundCommandsCount() {
        func process(_ pid: Int32, _ command: String, age: TimeInterval = 5) -> BackgroundShells.Found {
            .init(pid: pid, command: "/bin/zsh -c source x && eval '\(command)' < /dev/null", age: age)
        }
        var work = BackgroundWork()
        work.expect(["command": "tail -f \"app.log\"\nsecond", "description": "Watch the log"])
        let found = [process(1, #"tail -f "app.log"\012second"#), process(2, #"echo tail -f "app.log""#), process(3, "old one", age: 4000)]
        work.update(shells: found, isTurnOver: false)
        XCTAssertEqual(work.shells.map(\.task), ["Watch the log", "old one"])

        let started = work.shells[0].startedAt
        work.update(shells: found, isTurnOver: true)
        XCTAssertEqual(work.shells.map(\.pid), [1, 2, 3])
        XCTAssertEqual(work.shells[0].startedAt, started, "looking again changes nothing")
        work.update(shells: [], isTurnOver: true)
        XCTAssertTrue(work.isEmpty)
    }

    func testARunningSessionIsReadFromItsFile() throws {
        let json = #"{"pid":4242,"sessionId":"s1","cwd":"/code/app","startedAt":1700000000000,"kind":"interactive","entrypoint":"claude-desktop","name":"Fix the login","status":"idle"}"#
        let entry = try XCTUnwrap(RunningSessions.entry(Data(json.utf8)))
        XCTAssertEqual(entry.pid, 4242)
        XCTAssertEqual(entry.title, "Fix the login")
        XCTAssertFalse(entry.isBusy)
        XCTAssertTrue(entry.isDesktopApp)
        XCTAssertNil(RunningSessions.entry(Data("{}".utf8)))
    }

    func testAnOlderConnectionGetsTheNewEvents() {
        var old = ClaudeCodeIntegration.addingPerch(to: [:], helperPath: "/h/perch-hook")
        var hooks = old["hooks"] as? [String: Any] ?? [:]
        hooks["SubagentStart"] = nil
        hooks["SubagentStop"] = [["hooks": [["type": "command", "command": "./mine.sh"]]]]
        old["hooks"] = hooks
        XCTAssertEqual(ClaudeCodeIntegration.missingEvents(in: old), ["SubagentStart", "SubagentStop"])

        let updated = ClaudeCodeIntegration.addingHooks(for: ["SubagentStart", "SubagentStop"], to: old, helperPath: "/h/perch-hook")
        XCTAssertEqual(ClaudeCodeIntegration.missingEvents(in: updated), [])
        XCTAssertEqual(((updated["hooks"] as? [String: Any])?["SubagentStop"] as? [Any])?.count, 2, "the user's own stays")
    }
}

/// What the collapsed notch shows: what just happened first, then the latest question, and a
/// finished session until you look.
final class GlanceTests: XCTestCase {
    @MainActor
    private func makeCenter(hud: HUDCenter? = nil) throws -> AgentCenter {
        let defaults = UserDefaults.forTest()
        return AgentCenter(prefs: Preferences(defaults: defaults), hud: hud ?? HUDCenter())
    }

    @MainActor
    func testWhatJustHappenedIsNews() throws {
        let hud = HUDCenter()
        let center = try makeCenter(hud: hud)
        var newsID: String? { hud.news?.subject?.id }
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        XCTAssertEqual(newsID, "claude:a", "started working")
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "b", "prompt": "go"])
        XCTAssertEqual(newsID, "claude:b")
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Read", "tool_input": ["file_path": "/f"]])
        XCTAssertEqual(newsID, "claude:b", "carrying on isn't news")
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(newsID, "claude:a", "finishing is")
        XCTAssertEqual(center.activeSessions.map(\.id), ["claude:b"], "and nothing keeps it there after that")
    }

    @MainActor
    func testCompactingMidTurnKeepsTheSessionWorking() throws {
        let center = try makeCenter()
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        center.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": "x", "agent_type": "Explore"])
        center.simulate(["hook_event_name": "SessionStart", "session_id": "a", "source": "compact"])
        XCTAssertEqual(center.sessions.first?.state, .working, "the turn goes on after compacting")
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Read", "tool_input": ["file_path": "/f"]])
        XCTAssertEqual(center.sessions.first?.state, .working, "not done: no new prompt comes after compacting")
        XCTAssertEqual(center.sessions.first?.background.agents.count, 1, "its subagents run on")

        // Resuming does start with nothing going.
        center.simulate(["hook_event_name": "SessionStart", "session_id": "a", "source": "resume"])
        XCTAssertEqual(center.sessions.first?.state, .idle)
    }

    func testStandByDoesntReopenRightAfterClosing() {
        // Touch ID isn't input macOS counts: the Mac still looks idle for 10 minutes.
        XCTAssertFalse(StandByController.opensWhenIdle(idle: 600, sinceClosed: 3, minutes: 5))
        XCTAssertTrue(StandByController.opensWhenIdle(idle: 600, sinceClosed: 300, minutes: 5))
        XCTAssertFalse(StandByController.opensWhenIdle(idle: 10, sinceClosed: 9999, minutes: 5))
    }

    func testStandByDoesntLockTheMacWhileItShouldKeepGoing() {
        let opened = Date(timeIntervalSince1970: 0), later = Date(timeIntervalSince1970: 3600)
        XCTAssertEqual(StandByController.handoverCountsFrom(opened, keepsGoing: false, now: later), opened)
        XCTAssertEqual(StandByController.handoverCountsFrom(opened, keepsGoing: true, now: later), later, "the minutes start over")
    }

    @MainActor
    func testStayAwakeAndScreenOnKeepTheDisplayOn() async throws {
        let app = AppModel(defaults: UserDefaults.forTest())
        XCTAssertFalse(app.keepsGoing)
        app.stayAwake.setPreviewState(isOn: true)
        XCTAssertTrue(app.keepsGoing)
        app.stayAwake.setPreviewState(isOn: false)
        let screenOn = try XCTUnwrap(app.secondary.first { $0 is ScreenOnModule })
        await screenOn.setOn(true, source: .ui)
        XCTAssertTrue(app.keepsGoing)
        await screenOn.setOn(false, source: .ui)
        XCTAssertFalse(app.keepsGoing)
    }
}

final class ClaudeConfigTests: XCTestCase {
    func testFindsEveryConfigurationFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        for (folder, file) in [(".claude", "settings.json"), (".claude-work", "sessions"), (".claude-ipc", "inbox"), (".claudeish", "settings.json")] {
            try manager.createDirectory(at: home.appendingPathComponent(folder).appendingPathComponent(file == "settings.json" ? "" : file), withIntermediateDirectories: true)
            if file == "settings.json" { try Data("{}".utf8).write(to: home.appendingPathComponent(folder).appendingPathComponent(file)) }
        }
        defer { try? manager.removeItem(at: home) }
        XCTAssertEqual(ClaudeConfigs.all(in: home).map(\.lastPathComponent), [".claude", ".claude-work"], "not folders Claude Code doesn't use")
    }

    func testEachFolderKeepsItsOwnStatusLine() {
        XCTAssertEqual(ClaudeConfigs.chainName(forConfigDirectory: nil), "statusline-chain")
        XCTAssertEqual(ClaudeConfigs.chainName(forConfigDirectory: "/Users/me/.claude"), "statusline-chain")
        XCTAssertEqual(ClaudeConfigs.chainName(forConfigDirectory: "/Users/me/.claude-work"), "statusline-chain-claude-work")
        XCTAssertEqual(ClaudeConfigs.chainName(forConfigDirectory: "/Users/me/.claude-work/"), "statusline-chain-claude-work")
        XCTAssertEqual(ClaudeConfigs.command(for: URL(fileURLWithPath: "/Users/me/.claude-work")), "CLAUDE_CONFIG_DIR=~/.claude-work claude")
    }
}

/// Sessions that end, or are interrupted, without saying so.
final class UnannouncedEndTests: XCTestCase {
    @MainActor
    private func makeCenter() throws -> AgentCenter {
        let defaults = UserDefaults.forTest()
        return AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
    }

    @MainActor
    func testARequestOfASubagentThatIsGoneGoesWithTheTurn() throws {
        let center = try makeCenter()
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "agent_id": "x", "tool_name": "Bash"])
        let running: [[String: Any]] = [["id": "x", "type": "subagent", "status": "running"]]
        center.simulate(["hook_event_name": "Stop", "session_id": "a", "background_tasks": running])
        XCTAssertNotNil(center.openingApproval, "it still waits in the background")
        center.simulate(["hook_event_name": "Stop", "session_id": "a", "background_tasks": [[String: Any]]()])
        XCTAssertNil(center.openingApproval)
        XCTAssertEqual(center.sessions.first?.state, .done)
    }

    func testAWaitingHookThatGoesAwayIsNoticed() throws {
        let path = "/tmp/perch-test-\(UUID().uuidString.prefix(8)).sock"
        let hungUp = expectation(description: "hang-up")
        let answered = expectation(description: "answered")
        answered.isInverted = true
        let box = ReplyBox()
        let server = AgentSocketServer(path: path) { line, reply in
            box.replies.append(reply)
            let isFirst = box.replies.count == 1
            reply.onHangUp { isFirst ? hungUp.fulfill() : answered.fulfill() }
            if !isFirst { reply.send(Data("{}".utf8)) }
        }
        try server.start()
        defer { server.stop() }

        let helper = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("perch-hook")
        func run() throws -> Process {
            let process = Process()
            process.executableURL = helper
            process.arguments = ["claude"]
            process.environment = ["PERCH_SOCKET": path, "HOME": NSTemporaryDirectory()]
            let stdin = Pipe()
            process.standardInput = stdin
            process.standardOutput = Pipe()
            try process.run()
            stdin.fileHandleForWriting.write(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s"}"#.utf8))
            try stdin.fileHandleForWriting.close()
            return process
        }
        let cancelled = try run()
        Thread.sleep(forTimeInterval: 0.5)
        cancelled.terminate()
        wait(for: [hungUp], timeout: 3)
        try run().waitUntilExit()
        wait(for: [answered], timeout: 0.5)
    }

    func testInterruptedSubagentsAreForgottenButListedOnesStay() {
        var work = BackgroundWork()
        work.start("gone", type: "Explore")
        work.forgetSilentAgents(now: .now.addingTimeInterval(60))
        XCTAssertEqual(work.agents.count, 1, "it may be in a long command")
        work.reconcile(stopEvent: ["background_tasks": [["id": "listed", "type": "subagent"]]])
        work.start("gone", type: "Explore")
        work.forgetSilentAgents(now: .now.addingTimeInterval(700))
        XCTAssertEqual(Array(work.agents.keys), ["listed"])
    }

    func testOnlySessionsWithNothingLeftGoStale() {
        var session = AgentSession(id: "s", agent: .claude, cwd: "/a", state: .done, startedAt: .distantPast, updatedAt: .distantPast)
        XCTAssertTrue(AgentCenter.isStale(session, before: .now))
        session.background.shells = [.init(task: "export")]
        XCTAssertFalse(AgentCenter.isStale(session, before: .now))
        session.background.shells = []
        session.question = TurnQuestion(wrapUp: ["ask": "Go on?"])
        XCTAssertFalse(AgentCenter.isStale(session, before: .now))
    }

    func testTheListFoldsOldSessionsButKeepsThemAClickAway() {
        let sessions = (0..<9).map { AgentSession(id: "\($0)", agent: .claude, cwd: "/a", state: .idle, startedAt: .now, updatedAt: .now) }
        func ids(_ old: Set<String>, all: Bool = false) -> ([String], Int) {
            let (shown, hidden) = AgentCenter.listed(sessions, old: old, showsAll: all)
            return (shown.map(\.id), hidden)
        }
        XCTAssertEqual(ids([]).0, ["0", "1", "2", "3"])
        XCTAssertEqual(ids([]).1, 5)
        XCTAssertEqual(ids(["2", "3", "4", "5", "6", "7", "8"]).0, ["0", "1"])
        XCTAssertEqual(ids(Set(sessions.map(\.id))).0, ["0"], "one shows however old")
        XCTAssertEqual(ids(["8"], all: true).1, 0)
    }

    @MainActor
    func testTheLastUsedSessionComesFirstAmongThoseAtRest() throws {
        let center = try makeCenter()
        for id in ["a", "b"] { center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": id, "prompt": "go"]) }
        for id in ["b", "a"] { center.simulate(["hook_event_name": "Stop", "session_id": id]) }
        XCTAssertEqual(center.sessions.map(\.id), ["claude:a", "claude:b"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "b", "prompt": "more"])
        center.simulate(["hook_event_name": "Stop", "session_id": "b"])
        XCTAssertEqual(center.sessions.map(\.id), ["claude:b", "claude:a"])
    }

    func testAnotherProgramWithTheSameNumberIsNotTheSession() {
        let me = ProcessInfo.processInfo.processIdentifier
        XCTAssertTrue(RunningSessions.isRunning(me, since: .now))
        XCTAssertFalse(RunningSessions.isRunning(me, since: .now.addingTimeInterval(-86_400)))
    }

    @MainActor
    func testTheRequestOnScreenIsNotReplacedByAnother() throws {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        for id in ["old", "new"] { app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": id, "prompt": "go"]) }
        app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "new", "tool_name": "Bash"])
        model.updateRequestingSession()
        app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "old", "tool_name": "Bash"])
        model.updateRequestingSession()
        XCTAssertEqual(model.requestingSessionID, "claude:new")
        app.agents.decide("claude:new", allow: true)
        model.updateRequestingSession()
        XCTAssertEqual(model.requestingSessionID, "claude:old")
        app.agents.answerLater("claude:old")
        model.updateRequestingSession()
        XCTAssertNil(model.requestingSessionID)
    }

    private final class ReplyBox: @unchecked Sendable {
        var replies: [AgentReply] = []
    }
}

final class KioskTests: XCTestCase {
    /// macOS raises an exception it's impossible to catch for a set of presentation options it
    /// doesn't accept, so the set is checked by the rules it has to follow.
    @MainActor
    func testTheKioskOptionsAreASetMacOSAccepts() {
        let options = Kiosk.testOptions
        XCTAssertTrue(options.contains(.hideDock), "every disable option needs the Dock hidden")
        XCTAssertFalse(options.contains(.autoHideDock), "hidden and auto-hidden can't go together")
        XCTAssertTrue(options.isSuperset(of: [.disableProcessSwitching, .disableForceQuit, .disableSessionTermination]))
    }
}

final class InputBlockerTests: XCTestCase {
    private func key(_ code: Int, _ flags: CGEventFlags = []) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
        event.flags = flags
        return event
    }

    func testThePasswordFieldGetsTypingButNotWaysOut() throws {
        XCTAssertFalse(InputBlocker.leavesStandBy(try key(kVK_ANSI_P)))
        XCTAssertFalse(InputBlocker.leavesStandBy(try key(kVK_ANSI_P, .maskShift)))
        XCTAssertFalse(InputBlocker.leavesStandBy(try key(kVK_ANSI_V, .maskCommand)), "pasting")
        XCTAssertTrue(InputBlocker.leavesStandBy(try key(kVK_Tab, .maskCommand)))
        XCTAssertTrue(InputBlocker.leavesStandBy(try key(kVK_Space, .maskCommand)))
        XCTAssertTrue(InputBlocker.leavesStandBy(try key(kVK_ANSI_Q, .maskCommand)))
        XCTAssertTrue(InputBlocker.leavesStandBy(try key(kVK_RightArrow, .maskControl)), "the next Space")
        XCTAssertTrue(InputBlocker.leavesStandBy(try key(kVK_F3)), "Mission Control")
    }

    func testAWrongPasswordIsRefused() {
        XCTAssertFalse(StandByController.isPassword("definitely-not-it-\(UUID())", of: NSUserName()))
        XCTAssertFalse(StandByController.isPassword("x", of: "no-such-user-\(UUID())"))
    }
}

final class TurnQuestionTests: XCTestCase {
    private let wrapUp: [String: Any] = [
        "recap": "Added the timeout.", "ask": "Commit and push?", "actions": [["label": "Yes, 0.2 s"], ["action": "create_pr"]],
    ]

    @MainActor
    func testAQuestionAtTheEndNeedsYouUntilYouAnswer() throws {
        let defaults = UserDefaults.forTest()
        let hud = HUDCenter()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: hud)
        var played: [String] = []
        center.playSound = { played.append($0) }
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "b", "prompt": "other"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": wrapUp])
        XCTAssertEqual(center.sessions.last?.state, .working, "the turn isn't over yet")
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])

        let session = try XCTUnwrap(center.sessions.first)
        XCTAssertEqual(session.id, "claude:a", "before the one that works")
        XCTAssertEqual(session.state, .waiting)
        XCTAssertEqual(session.badgeGlance.text, "Commit and push?")
        XCTAssertEqual(session.question?.options, ["Yes, 0.2 s", "Create Pr"])
        XCTAssertEqual(played, ["Funk"])
        XCTAssertNil(hud.current)
        XCTAssertNil(center.openingApproval, "it can't be answered in the notch, so it doesn't open it")

        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "yes"])
        XCTAssertNil(center.sessions.first { $0.id == "claude:a" }?.question)
        XCTAssertNil(TurnQuestion(wrapUp: ["recap": "Done."]))
    }

    func testTheTranscriptTellsWhatASessionWaitsFor() throws {
        func line(_ type: String, _ content: Any, _ more: [String: Any] = [:]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["type": type, "message": ["content": content]].merging(more) { $1 }) + Data("\n".utf8)
        }
        let call: [[String: Any]] = [["type": "tool_use", "name": "mcp__ccd_turn__wrap_up", "input": wrapUp]]
        let result: [[String: Any]] = [["type": "tool_result", "content": "ok"]]
        var lines = try Data("cut off\"}\n".utf8) + line("user", "fix it") + line("assistant", call) + line("user", result)
        var tail = TranscriptTail(lines: lines)
        XCTAssertEqual(tail.question?.question, "Commit and push?")
        XCTAssertEqual(tail.lastPrompt, "fix it")

        lines += try line("assistant", [["type": "tool_use", "name": "mcp__ccd_turn__wrap_up", "input": ["ask": "sub?"]]], ["isSidechain": true])
        XCTAssertEqual(TranscriptTail(lines: lines).question?.question, "Commit and push?")
        lines += try line("user", [["type": "text", "text": "<task-notification>x</task-notification>"]])
        tail = TranscriptTail(lines: lines)
        XCTAssertNil(tail.question)
        XCTAssertEqual(tail.lastPrompt, "fix it")
        lines += try line("user", "This session is being continued", ["isCompactSummary": true])
        XCTAssertEqual(TranscriptTail(lines: lines).lastPrompt, "fix it", "a summary isn't yours")

        // Your prompt can be far back.
        let projects = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: projects) }
        try FileManager.default.createDirectory(at: projects.appendingPathComponent("p"), withIntermediateDirectories: true)
        for _ in 0..<20 { lines += try line("user", [["type": "tool_result", "content": String(repeating: "x", count: 1000)]]) }
        try lines.write(to: projects.appendingPathComponent("p/s.jsonl"))
        XCTAssertEqual(TranscriptTail.read(sessionID: "s", in: [projects], bytes: 2000)?.lastPrompt, "fix it")
        let short = try XCTUnwrap(TranscriptTail.read(sessionID: "s", in: [projects], bytes: 2000, most: 4000))
        XCTAssertNil(short.lastPrompt, "but it doesn't read on forever")
    }

    @MainActor
    func testDoneIsNewsForAFewMinutes() throws {
        let center = AgentCenter(prefs: Preferences(defaults: .forTest()), hud: HUDCenter())
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        center.settleFinished()
        XCTAssertEqual(center.sessions.first?.state, .done)
        center.settleFinished(now: .now.addingTimeInterval(AgentCenter.doneFor + 1))
        XCTAssertEqual(center.sessions.first?.state, .idle)

        // One that asks something still does.
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": wrapUp])
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        center.settleFinished(now: .now.addingTimeInterval(AgentCenter.doneFor + 1))
        XCTAssertEqual(center.sessions.first?.state, .waiting)
    }

    @MainActor
    func testAClickListsDetailsUnlessTheSessionWaitsForYou() throws {
        let app = AppModel(defaults: UserDefaults.forTest())
        var closed = 0
        app.closeTransientUI = { closed += 1 }
        func session() throws -> AgentSession { try XCTUnwrap(app.agents.sessions.first) }

        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        app.sessionClicked(try session())
        XCTAssertEqual(app.agents.selectedSessionID, "claude:a")
        app.sessionClicked(try session())
        XCTAssertNil(app.agents.selectedSessionID)
        XCTAssertEqual(closed, 0)

        app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash"])
        app.sessionClicked(try session())
        XCTAssertNil(app.agents.selectedSessionID)
        XCTAssertNil(app.agents.pendingApproval, "left to the app's own prompt")
        XCTAssertEqual(closed, 1)
    }

    @MainActor
    func testTheRightSideBesideTheCameraOpensTheSessionShown() throws {
        let app = AppModel(defaults: UserDefaults.forTest())
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        XCTAssertNil(model.sessionShown(at: 200), "no agent beside the camera: the notch opens")
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        XCTAssertEqual(model.sessionShown(at: 200)?.id, "claude:a", "working")
        app.agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": wrapUp])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(model.sessionShown(at: 200)?.id, "claude:a", "asking")
        XCTAssertNil(model.sessionShown(at: -200), "the name opens the notch")
        XCTAssertNil(model.sessionShown(at: 20), "and so does the camera")
    }

    @MainActor
    func testWhatClaudeCodeSendsByItselfIsNotYourPrompt() throws {
        let center = AgentCenter(prefs: Preferences(defaults: UserDefaults.forTest()), hud: HUDCenter())
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the login"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "<monitor-event task=\"b1\">tick</monitor-event>"])
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "<task-notification>\ndone</task-notification>"])
        XCTAssertEqual(center.sessions.first?.lastPrompt, "fix the login")
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "<3 thanks, a < b"])
        XCTAssertEqual(center.sessions.first?.lastPrompt, "<3 thanks, a < b", "your own may start with <")
    }

    @MainActor
    func testOnlyTheClaudeAppsSessionsHaveALink() {
        var session = AgentSession(id: "s", agent: .claude, cwd: "/a", state: .idle, startedAt: .now, updatedAt: .now)
        session.appSessionID = "local_1a2b-3c"
        XCTAssertNil(TerminalJumper.sessionLink(session))
        session.terminal = TerminalInfo(environment: ["__CFBundleIdentifier": "com.anthropic.claudefordesktop"])
        XCTAssertEqual(TerminalJumper.sessionLink(session)?.absoluteString, "claude://code/continue?session=local_1a2b-3c")
        session.appSessionID = "local_x&y=1"
        XCTAssertNil(TerminalJumper.sessionLink(session))
    }
}

final class AgentCharacterTests: XCTestCase {
    @MainActor
    func testTheSleepingOwlMovesOnceAndTheOthersKeepMoving() throws {
        try XCTSkipIf(Motion.reduceMotion)
        func film(_ character: AgentCharacter) throws -> (animation: CAAnimation, layer: CALayer) {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 24, height: 21), styleMask: [], backing: .buffered, defer: false)
            let view = CharacterNSView(frame: window.contentLayoutRect)
            window.contentView = view
            view.show(character)
            let layer = try XCTUnwrap(view.layer?.sublayers?.first)
            return (try XCTUnwrap(layer.animation(forKey: "film")), layer)
        }
        let asleep = try film(.manager(.idle))
        XCTAssertEqual(asleep.animation.repeatCount, 0)
        XCTAssertTrue(asleep.animation.isRemovedOnCompletion, "then the layer's own picture shows")
        let last = (asleep.animation as? CAKeyframeAnimation)?.values?.last as AnyObject
        XCTAssertTrue(asleep.layer.contents as AnyObject === last, "with the z over its head")
        XCTAssertEqual(try film(.worker).animation.repeatCount, .infinity)
    }

    func testEveryFrameStaysOnTheGridAndDraws() {
        for character in AgentCharacter.all {
            XCTAssertGreaterThan(character.frames.count, 1, "\(character) moves")
            for frame in character.frames {
                XCTAssertNotNil(character.image(of: frame))
                for part in frame.parts {
                    for (row, line) in part.rows.enumerated() {
                        for (column, letter) in line.enumerated() where letter != "." {
                            XCTAssertNotNil(character.color(letter), "\(letter)")
                            XCTAssertTrue((0..<AgentCharacter.columns).contains(part.x + column), "\(character)")
                            XCTAssertTrue((0..<AgentCharacter.rows).contains(part.y + row), "\(character)")
                        }
                    }
                }
            }
        }
    }
}

final class AgentPlanTests: XCTestCase {
    private let tool = "mcp__ccd_turn__update_plan"
    private let items: [[String: Any]] = [
        ["content": "Find it", "status": "in_progress"], ["content": "Fix it", "status": "pending"], ["content": "Test it", "status": "pending"],
    ]

    func testStepsAdvance() throws {
        var plan = AgentPlan.updating(nil, tool: tool, input: ["intro": "I'll fix\nit.", "items": items])
        XCTAssertEqual(plan?.intro, "I'll fix it.")
        XCTAssertEqual(plan?.remaining.map(\.text), ["Find it", "Fix it", "Test it"])
        plan = AgentPlan.updating(plan, tool: tool, input: ["advance": true])
        XCTAssertEqual(plan?.remaining.map(\.text), ["Fix it", "Test it"])
        plan = AgentPlan.updating(plan, tool: tool, input: ["done": [2, 9], "start": 3])
        XCTAssertEqual(plan?.remaining, [.init(text: "Test it", state: .inProgress)])
        XCTAssertNil(AgentPlan.updating(plan, tool: "mcp__ccd_turn__wrap_up", input: [:]))
        XCTAssertNil(AgentPlan.updating(nil, tool: tool, input: ["advance": true]), "a list Perch never saw")
    }

    @MainActor
    func testAMessageMidTurnKeepsThePlanAndStopDropsIt() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Read", "tool_input": ["file_path": "/a.swift"]])
        center.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": tool, "tool_input": ["items": items]])
        XCTAssertEqual(center.sessions.first?.activity, "Reading a.swift", "keeping a plan isn't an activity")
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "also this"])
        XCTAssertNotNil(center.sessions.first?.plan)
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertNil(center.sessions.first?.plan)
    }

    @MainActor
    func testTheNotchStaysShortUnlessFullTextIsOn() throws {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        let ask = "Should the Expenses card treat ad spend as a cost?"
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/api", "prompt": "go"])
        app.agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": tool, "tool_input": ["intro": "I'll fix it.", "items": items]])
        app.agents.simulate(title: "Postman alternatives for API testing", shells: [], in: "claude:a")

        XCTAssertFalse(app.prefs.notchShowsFullAgentText, "off by default")
        XCTAssertEqual(model.glanceBadge?.name, "api")
        XCTAssertNil(model.glanceBadge?.intro)
        XCTAssertEqual(model.glanceBadge?.steps, [])
        XCTAssertEqual(model.badgeWing, NotchModel.shortAgentWing)
        app.prefs.notchShowsFullAgentText = true
        XCTAssertEqual(model.glanceBadge?.name, "Postman alternatives for API testing")
        XCTAssertEqual(model.glanceBadge?.intro, "I'll fix it.")
        XCTAssertEqual(model.badgeWing, model.planWing)

        app.agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": ["recap": "Done.", "ask": ask]])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(model.glanceBadge?.glance.text, ask)
        app.prefs.notchShowsFullAgentText = false
        XCTAssertEqual(model.glanceBadge?.glance.text, "asks you")
        XCTAssertEqual(model.badgeWing, NotchModel.shortAgentWing)
    }

    @MainActor
    func testTheLightHasAPartForEachBusyAgent() throws {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        app.prefs.setupPutOff = true
        app.prefs.agentDisplay = .never
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        for id in ["b", "a"] {
            app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": id, "cwd": "/code/\(id)", "prompt": "go"])
        }
        XCTAssertEqual(app.prefs.notchLight, .glow, "on by default")
        app.prefs.notchLight = .line
        XCTAssertEqual(Preferences(defaults: defaults).notchLight, .line, "kept for the next launch")
        XCTAssertEqual(model.light.map(\.id), ["claude:b", "claude:a"], "in the order they started")
        XCTAssertEqual(model.targetPhase, .idle, "nothing beside the camera")

        app.agents.simulate(["hook_event_name": "PreToolUse", "session_id": "b", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": ["recap": "Done.", "ask": "Ship it?"]])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "b"])
        XCTAssertEqual(model.light.map(\.state), [.waiting, .working])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        XCTAssertEqual(model.light.map(\.state), [.waiting, .done], "green for as long as the message says so")
        app.hud.dismiss()
        XCTAssertEqual(model.light, [NotchLightPart(id: "claude:b", state: .waiting)])

        for index in 0..<8 {
            app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "n\(index)", "cwd": "/code/n", "prompt": "go"])
        }
        XCTAssertEqual(model.light.count, NotchScene.maxLightParts)
        XCTAssertTrue(model.light.contains { $0.state == .waiting }, "one that needs you keeps its part")

        app.previewNotchLight()
        XCTAssertEqual(model.light, NotchLightPart.sample, "a style just picked shows with samples")
        XCTAssertEqual(model.light.count, 3)
        app.prefs.notchLight = .off
        XCTAssertEqual(model.light, [])
    }

    /// While the tour asks how the notch should look, the notch shows it with samples only.
    @MainActor
    func testTheTourShowsYourChoicesInTheNotch() {
        let app = AppModel(defaults: .forTest())
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        XCTAssertTrue(model.showsSetupBadge)
        app.startShowcase()
        XCTAssertEqual(model.targetPhase, .badge)
        XCTAssertEqual(model.glanceBadge?.name, "web-app")
        XCTAssertEqual(model.glanceBadge?.others, 1)
        XCTAssertEqual(Set(model.light.map(\.state)), [.working, .waiting], "a part for each sample")
        XCTAssertNil(model.sessionShown(at: 200), "there's no such session to open")

        app.prefs.agentDisplay = .never
        XCTAssertEqual(model.targetPhase, .idle, "not even what else would be there")
        XCTAssertEqual(model.light.count, 2, "but the light")
        app.prefs.notchLight = .off
        XCTAssertEqual(model.light, [])

        app.prefs.agentDisplay = .always
        app.stopShowcase()
        XCTAssertNil(model.scene.shown)

        // On a Mac without a notch there's nothing to choose.
        let tour = TourModel(hasNotch: false, hasSeveralDisplays: true)
        tour.step = .claude
        XCTAssertEqual(tour.next, .awake)
        XCTAssertEqual(TourModel(hasNotch: true, hasSeveralDisplays: true).steps, TourStep.allCases)
        XCTAssertEqual(TourModel(hasNotch: true, hasSeveralDisplays: false).steps, TourStep.allCases.filter { $0 != .display })
    }

    @MainActor
    func testAVirtualNotchShowsOnlyWithSomethingToSay() {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        app.prefs.setupPutOff = true
        app.prefs.notchShowsBadge = false
        app.prefs.notchLight = .off
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 5120, height: 1440), notchWidth: 180, notchHeight: 30, isVirtual: true))
        XCTAssertTrue(model.isHidden)
        XCTAssertEqual(model.bodySize(for: .idle).height, 0)

        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/api", "prompt": "go"])
        XCTAssertEqual(model.targetPhase, .badge)
        XCTAssertFalse(model.isHidden)

        app.prefs.agentDisplay = .never
        XCTAssertTrue(model.isHidden)
        app.prefs.notchLight = .glow
        XCTAssertEqual(model.targetPhase, .idle)
        XCTAssertFalse(model.isHidden, "the light needs a notch to shine under")
        XCTAssertEqual(model.bodySize(for: .idle).height, 30)
    }

    @MainActor
    func testAVirtualNotchStaysOutOfFullScreenApps() {
        let app = AppModel(defaults: .forTest())
        app.prefs.setupPutOff = true
        let frame = CGRect(x: 0, y: 0, width: 5120, height: 1440)
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: frame, notchWidth: 180, notchHeight: 30, isVirtual: true))
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/api", "prompt": "go"])
        let news = News(message: HUDMessage(symbol: "sun.max", title: "Stay Awake", value: "On", tint: .orange), seconds: 1)
        XCTAssertEqual(model.targetPhase, .badge)
        XCTAssertFalse(model.light.isEmpty)
        XCTAssertTrue(model.canShow(news))

        model.isOverFullScreen = true
        XCTAssertEqual(model.targetPhase, .idle)
        XCTAssertTrue(model.isHidden)
        XCTAssertFalse(model.canShow(news))
        model.isExpanded = true
        XCTAssertEqual(model.targetPhase, .expanded, "stays open if it was")
        model.isExpanded = false

        app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        XCTAssertNotNil(app.agents.openingApproval)
        XCTAssertEqual(model.targetPhase, .expanded, "a request still opens it")
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])

        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "go"])
        app.prefs.notchHidesInFullScreen = false
        XCTAssertEqual(model.targetPhase, .badge)
        app.prefs.notchHidesInFullScreen = true
        model.geometry.isVirtual = false
        XCTAssertEqual(model.targetPhase, .badge, "a real notch is there anyway")
    }

    func testFullScreenIsToldFromATallWindow() {
        let display = CGRect(x: 5120, y: 174, width: 1512, height: 982)
        typealias Window = FullScreenSpace.Window
        let app = Window(layer: 0, bounds: display)
        let menuBar = Window(layer: 24, bounds: CGRect(x: 5120, y: 174, width: 1512, height: 33))
        let desktop = Window(layer: Int(CGWindowLevelForKey(.desktopIconWindow)), bounds: display)
        let otherMenuBar = Window(layer: 24, bounds: CGRect(x: 0, y: 0, width: 5120, height: 30))
        func isFullScreen(_ windows: Window...) -> Bool { FullScreenSpace.isShown(on: display, windows: windows) }

        XCTAssertTrue(isFullScreen(app, otherMenuBar), "another display's menu bar doesn't matter")
        XCTAssertFalse(isFullScreen(app, menuBar, desktop), "on its way out")
        XCTAssertFalse(isFullScreen(app, desktop), "as tall as the display, with the menu bar set to hide")
        XCTAssertFalse(isFullScreen(menuBar, desktop))
        XCTAssertFalse(isFullScreen())
        let left = Window(layer: 0, bounds: CGRect(x: 5120, y: 174, width: 750, height: 982))
        XCTAssertTrue(isFullScreen(left), "two side by side")
    }

    @MainActor
    func testTheNotchPicksItsDisplay() {
        let monitor = CGRect(x: 0, y: 0, width: 5120, height: 1440)
        let macBook = CGRect(x: 1000, y: -982, width: 1512, height: 982)
        func pick(_ choice: NotchScreen, at pointer: CGPoint, builtIn: Int? = 1, current: CGRect? = nil, isHeld: Bool = false) -> Int? {
            choice.index(in: builtIn == nil ? [monitor] : [monitor, macBook], builtIn: builtIn, pointer: pointer, current: current, isHeld: isHeld)
        }
        let onMonitor = CGPoint(x: 2000, y: 700), onMacBook = CGPoint(x: 2000, y: -500)
        XCTAssertEqual(pick(.pointer, at: onMonitor), 0)
        XCTAssertEqual(pick(.pointer, at: onMacBook), 1)
        XCTAssertEqual(pick(.pointer, at: CGPoint(x: 2560, y: 1440)), 0, "the very top edge")
        XCTAssertEqual(pick(.pointer, at: CGPoint(x: 1756, y: 0)), 1, "the edge between two displays is the lower one's top")
        XCTAssertEqual(pick(.pointer, at: onMonitor, current: macBook, isHeld: true), 1, "stays while open")
        XCTAssertEqual(pick(.pointer, at: onMonitor, builtIn: nil, current: macBook, isHeld: true), 0, "its display is gone")
        XCTAssertEqual(pick(.pointer, at: CGPoint(x: -50, y: -50), current: macBook), 1, "on none")
        XCTAssertEqual(pick(.main, at: onMacBook), 0)
        XCTAssertEqual(pick(.builtIn, at: onMonitor), 1)
        XCTAssertEqual(pick(.builtIn, at: onMonitor, builtIn: nil), 0, "lid closed")
        for main in [true, false] {
            XCTAssertEqual(NotchScreen.main.isOnBuiltIn(followed: !main, mainIsBuiltIn: main), main)
            XCTAssertTrue(NotchScreen.builtIn.isOnBuiltIn(followed: false, mainIsBuiltIn: main))
            XCTAssertEqual(NotchScreen.pointer.isOnBuiltIn(followed: main, mainIsBuiltIn: !main), main)
        }
        XCTAssertNil(NotchScreen.pointer.index(in: [], builtIn: nil, pointer: .zero, current: nil, isHeld: false))

        let defaults = UserDefaults.forTest()
        let prefs = Preferences(defaults: defaults)
        XCTAssertEqual(prefs.notchScreen, .pointer)
        prefs.notchScreen = .main
        XCTAssertEqual(Preferences(defaults: defaults).notchScreen, .main, "kept for the next launch")
    }

    @MainActor
    func testEveryLightStyleFitsUnderTheNotch() {
        for style in NotchLightStyle.allCases where style != .off {
            for count in 1...NotchScene.maxLightParts {
                let frames = NotchLight.frames(style: style, states: Array(repeating: .waiting, count: count), width: 175)
                XCTAssertEqual(frames.count, count)
                let all = frames.flatMap { $0 }
                XCTAssertGreaterThanOrEqual(all.map(\.minX).min() ?? -.infinity, -97, "\(style) \(count)")
                XCTAssertLessThanOrEqual(all.map(\.maxX).max() ?? .infinity, 97, "\(style) \(count)")
                XCTAssertEqual(frames.map { $0[0].midX }, frames.map { $0[0].midX }.sorted(), "in order")
            }
        }
    }

    @MainActor
    func testOwlsAreTheDefaultLookAndDotsCountTheWorkers() throws {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        let model = NotchModel(app: app, geometry: NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1500, height: 900), notchWidth: 180, notchHeight: 32))
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/api", "prompt": "go"])
        app.agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": "x", "agent_type": "Explore"])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])

        XCTAssertEqual(app.prefs.agentLook, .owls)
        XCTAssertEqual(model.glanceBadge?.workers, 1)
        app.prefs.agentLook = .dots
        XCTAssertEqual(model.glanceBadge?.workers, 0)
        XCTAssertEqual(model.glanceBadge?.glance.text, "1 agent")
        XCTAssertEqual(Preferences(defaults: defaults).agentLook, .dots, "kept for the next launch")
    }

    func testScrollDirectionFollowsTheText() {
        // Hebrew letters, written as escapes: right to left, whatever follows them.
        XCTAssertTrue(MarqueeText.isRightToLeft("\u{AB}\u{5E9}\u{5DC}\u{5D5}\u{5DD}\u{BB} tmux"))
        XCTAssertFalse(MarqueeText.isRightToLeft("1. Show \u{5E9}\u{5DC}\u{5D5}\u{5DD} in Perch"))
        let text = MarqueeText(runs: [.init(text: String(repeating: "long ", count: 30), color: .white)])
        XCTAssertGreaterThan(text.roundDuration(in: 120), 0)
        XCTAssertEqual(text.roundDuration(in: 5000), 0, "text that fits stays still")
    }
}

final class DoneMessageTests: XCTestCase {
    @MainActor
    func testAFinishedTurnSaysHowLongItTook() throws {
        let defaults = UserDefaults.forTest()
        let hud = HUDCenter()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: hud)
        center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/macos-sleep-cancel", "prompt": "test"])
        center.simulate(["hook_event_name": "Stop", "session_id": "a"])
        let message = try XCTUnwrap(hud.current)
        XCTAssertTrue(message.isDone)
        XCTAssertEqual(message.title, "macos-sleep-cancel")
        XCTAssertEqual(message.value, "Done")
        XCTAssertEqual(message.detail, "1s", "a turn under a second still reads as a time")
        XCTAssertEqual(HUDMessage.done("app", after: 4 * 60).detail, "4m")
        XCTAssertNil(HUDMessage.done("app").detail)
    }

    func testTheDotGridLightsThreeDotsAtATimeAndEachInTurn() {
        for step in 0..<9 {
            XCTAssertEqual((0..<9).filter { DotMatrixView.isLit($0, step: step) }.count, 3)
        }
        for dot in 0..<9 {
            XCTAssertEqual((0..<9).filter { DotMatrixView.isLit(dot, step: $0) }.count, 3, "every dot gets its turn")
        }
        XCTAssertEqual((0..<9).filter { DotMatrixView.isLit($0, step: 0) }, [0, 1, 5])
    }

    @MainActor
    func testTheWingsFitTheNameUpToALimit() {
        XCTAssertEqual(NotchModel.doneWing(for: .done("api")), NotchModel.baseHUDWing)
        let long = NotchModel.doneWing(for: .done("macos-sleep-cancel", after: 11))
        XCTAssertGreaterThan(long, NotchModel.baseHUDWing, "the whole name shows")
        XCTAssertEqual(NotchModel.doneWing(for: .done(String(repeating: "very-long-name-", count: 5))), NotchModel.Done.maxWing)
    }
}

final class AgentQuestionTests: XCTestCase {
    private let input: [String: Any] = ["questions": [
        [
            "question": "Which version bump should I use?",
            "header": "Version",
            "multiSelect": false,
            "options": [
                ["label": "Patch", "description": "Bug fixes only"],
                ["label": "Minor", "description": "New features, nothing breaks"],
            ],
        ],
        [
            "question": "Which sections should I include?",
            "header": "Sections",
            "multiSelect": true,
            "options": [
                ["label": "Introduction", "description": "Opening context"],
                ["label": "Usage", "description": ""],
                ["label": "Conclusion", "description": "Final summary"],
            ],
        ],
    ]]

    func testQuestionsAreReadFromTheToolInput() {
        let approval = PendingApproval(tool: "AskUserQuestion", input: input)
        XCTAssertEqual(approval.questions.map(\.header), ["Version", "Sections"])
        XCTAssertEqual(approval.questions[1].options.map(\.label), ["Introduction", "Usage", "Conclusion"])
        XCTAssertTrue(approval.questions[1].multiSelect)
        XCTAssertEqual(approval.detail, "", "questions show as options, not as raw JSON")
        XCTAssertTrue(PendingApproval(tool: "Bash", input: input).questions.isEmpty)
    }

    func testAnswersGoBackInClaudeCodesFormat() throws {
        let questions = AgentQuestion.questions(in: input)
        let selections: [String: Set<String>] = [
            "Which version bump should I use?": ["Minor"],
            "Which sections should I include?": ["Conclusion", "Introduction"],
        ]
        let updated = AgentCenter.answeredInput(input, questions: questions, selections: selections)
        let reply = try XCTUnwrap(AgentCenter.permissionReply(allow: true, updatedInput: updated))
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let hook = try XCTUnwrap(output["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(hook["hookEventName"] as? String, "PermissionRequest")
        let decision = try XCTUnwrap(hook["decision"] as? [String: Any])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        let updatedInput = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        XCTAssertEqual((updatedInput["questions"] as? [Any])?.count, 2, "the original questions go back too")
        XCTAssertEqual(updatedInput["answers"] as? [String: String], [
            "Which version bump should I use?": "Minor",
            // In Claude's order, not the order they were clicked.
            "Which sections should I include?": "Introduction, Conclusion",
        ])

        let skip = try XCTUnwrap(AgentCenter.permissionReply(allow: false, message: "Skipped"))
        let skipped = try XCTUnwrap(JSONSerialization.jsonObject(with: skip) as? [String: Any])
        let denial = try XCTUnwrap((skipped["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        XCTAssertEqual(denial["behavior"] as? String, "deny")
        XCTAssertEqual(denial["message"] as? String, "Skipped")
        XCTAssertNil(denial["updatedInput"])
    }

    @MainActor
    func testAnsweringSettlesTheSession() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "cwd": "/code/app", "tool_name": "AskUserQuestion", "tool_input": input])
        let session = try XCTUnwrap(center.pendingApproval)
        XCTAssertEqual(session.statusText, "Has 2 questions for you")
        XCTAssertEqual(session.badgeGlance.text, "asks you")

        center.answer(session.id, selections: ["Which version bump should I use?": ["Patch"]])
        XCTAssertNil(center.pendingApproval)
        XCTAssertEqual(center.sessions.first?.activity, "Answered")
    }

    @MainActor
    func testApprovalShortcutsAreOnlyRegisteredForTheRequestOnScreen() throws {
        let app = AppModel(defaults: .forTest())
        func isRegistered() -> [Bool] {
            ApprovalAction.allCases.map { app.hotKeys.isRegistered($0.shortcutName) }
        }
        app.agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "cwd": "/code/app", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        let session = try XCTUnwrap(app.agents.openingApproval)
        let approval = try XCTUnwrap(session.approval)

        app.startApprovalShortcuts(for: approval, of: session.id)
        XCTAssertEqual(isRegistered(), [false, false, false, false], "none until you set them")

        let allow = KeyCombo(keyCode: kVK_F18, modifiers: [.control, .option, .command])
        let deny = KeyCombo(keyCode: kVK_F19, modifiers: [.control, .option, .command])
        app.prefs.setShortcut(allow, for: ApprovalAction.allow.shortcutName)
        app.prefs.setShortcut(allow, for: ApprovalAction.deny.shortcutName)
        app.registerShortcuts()
        XCTAssertTrue(app.hasSameApprovalShortcuts)
        XCTAssertEqual(isRegistered(), [false, false, false, false], "the same keys can't mean both")

        app.prefs.setShortcut(deny, for: ApprovalAction.deny.shortcutName)
        app.prefs.setShortcut(KeyCombo(keyCode: kVK_F17, modifiers: [.control, .option, .command]), for: ApprovalAction.later.shortcutName)
        app.prefs.setShortcut(KeyCombo(keyCode: kVK_F16, modifiers: [.control, .option, .command]), for: ApprovalAction.answerInApp.shortcutName)
        app.registerShortcuts()
        XCTAssertEqual(isRegistered(), [true, true, true, true])

        let another = PendingApproval(tool: "Bash", input: ["command": "pwd"])
        app.stopApprovalShortcuts(for: another)
        XCTAssertEqual(isRegistered(), [true, true, true, true], "another request going away changes nothing")
        app.stopApprovalShortcuts(for: approval)
        XCTAssertEqual(isRegistered(), [false, false, false, false])

        let questions = PendingApproval(tool: "AskUserQuestion", input: ["questions": [["question": "Which?", "options": [["label": "A"]]]]])
        app.startApprovalShortcuts(for: questions, of: session.id)
        XCTAssertEqual(isRegistered(), [false, false, true, true], "questions can only be put off or left to the app")
        app.stopApprovalShortcuts(for: questions)
    }

    func testTheCardGrowsWithItsQuestionsAndStopsAtALimit() {
        func height(_ input: [String: Any], tool: String = "AskUserQuestion") -> CGFloat {
            var session = AgentSession(id: "s", agent: .claude, cwd: "/a", state: .waiting, startedAt: .now, updatedAt: .now)
            session.requests = [.init(approval: PendingApproval(tool: tool, input: input), place: .notch)]
            return NotchModel.List.sessionCardHeight(for: session, listWidth: 476)
        }
        let one = height(["questions": [(input["questions"] as! [[String: Any]])[0]]])
        let two = height(input)
        let sections = (input["questions"] as! [[String: Any]])[1]
        let four = height(["questions": Array(repeating: sections, count: 4)])
        XCTAssertGreaterThan(two, one)
        XCTAssertEqual(four, two, "one question to a page, as tall as the tallest")
        XCTAssertEqual(two, height(["questions": [sections]]) + 26 + 12, "the tabs, and room for the longest question")
        let endless = ["question": "Which?", "options": (0..<30).map { ["label": "Option \($0)"] }] as [String: Any]
        XCTAssertEqual(height(["questions": [endless]]), 82 + 8 + 440 + 8 + 28)

        let short = height(["command": "ls"], tool: "Bash")
        let long = height(["command": Array(repeating: "echo step", count: 8).joined(separator: "\n")], tool: "Bash")
        let huge = height(["command": Array(repeating: "echo step", count: 200).joined(separator: "\n")], tool: "Bash")
        XCTAssertGreaterThan(long, short + 80, "every line of a long command shows")
        XCTAssertLessThanOrEqual(huge, 82 + 8 + 20 + 15 + 6 + 220 + 8 + 30 + 8 + 28)
    }

    func testPagesGoRoundUntilEveryQuestionHasAnAnswer() {
        let questions = AgentQuestion.questions(in: input) + [AgentQuestion(question: "When?", header: "", options: [.init(label: "Now", description: "")], multiSelect: false)]
        var draft = QuestionDraft()
        XCTAssertEqual(draft.nextPage(of: questions), 1)
        XCTAssertNil(draft.nextPage(of: [questions[0]]), "a single question has no other")

        // Going to the last one by its tab, the next is the first without an answer.
        draft.page = 2
        draft.pick("Now", for: questions[2])
        XCTAssertEqual(draft.nextPage(of: questions), 0)
        draft.page = 0
        draft.pick("Minor", for: questions[0])
        XCTAssertEqual(draft.nextPage(of: questions), 1)
        draft.page = 1
        draft.pick("Usage", for: questions[1])
        XCTAssertNil(draft.nextPage(of: questions), "all answered: Submit")
    }

    func testPickingAndTypingReplaceEachOther() {
        let questions = AgentQuestion.questions(in: input)
        var draft = QuestionDraft()
        draft.pick("Patch", for: questions[0])
        draft.pick("Minor", for: questions[0])
        XCTAssertEqual(draft.selections[questions[0].question], ["Minor"])
        draft.type("2.0 beta", for: questions[0])
        XCTAssertNil(draft.selections[questions[0].question])
        XCTAssertTrue(draft.isAnswered(questions[0]))
        draft.type("  ", for: questions[0])
        XCTAssertFalse(draft.isAnswered(questions[0]))

        // Several can go together, with an answer of your own.
        draft.pick("Usage", for: questions[1])
        draft.type("FAQ", for: questions[1])
        draft.pick("Introduction", for: questions[1])
        XCTAssertEqual(draft.selections[questions[1].question], ["Usage", "Introduction"])
        draft.pick("Usage", for: questions[1])
        XCTAssertEqual(draft.selections[questions[1].question], ["Introduction"])
        XCTAssertEqual(draft.typed[questions[1].question], "FAQ")
    }

    @MainActor
    func testPicksStayWhenTheNotchClosesForLater() throws {
        let defaults = UserDefaults.forTest()
        let center = AgentCenter(prefs: Preferences(defaults: defaults), hud: HUDCenter())
        center.simulate(["hook_event_name": "PermissionRequest", "session_id": "a", "cwd": "/code/app", "tool_name": "AskUserQuestion", "tool_input": input])
        let session = try XCTUnwrap(center.pendingApproval), approval = try XCTUnwrap(session.approval)
        center.changeDraft(of: approval) {
            $0.pick("Patch", for: approval.questions[0])
            $0.page = 1
        }
        center.answerLater(session.id)
        let draft = try XCTUnwrap(center.pendingApproval?.approval?.draft)
        XCTAssertEqual(draft.page, 1)
        XCTAssertTrue(draft.isAnswered(approval.questions[0]))
    }

    func testATypedAnswerGoesBackWithThePicks() {
        let questions = AgentQuestion.questions(in: input)
        let updated = AgentCenter.answeredInput(
            input, questions: questions,
            selections: ["Which sections should I include?": ["Usage"]],
            typed: ["Which version bump should I use?": " 2.0 beta ", "Which sections should I include?": "FAQ"]
        )
        XCTAssertEqual(updated["answers"] as? [String: String], [
            "Which version bump should I use?": "2.0 beta",
            "Which sections should I include?": "Usage, FAQ",
        ])
    }
}

/// Runs the real `perch-hook` binary against the socket server.
final class AgentTransportTests: XCTestCase {
    private var helperURL: URL? {
        let url = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("perch-hook")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private func socketPath() -> String {
        "/tmp/perch-test-\(UUID().uuidString.prefix(8)).sock"
    }

    private func runHelper(_ helper: URL, socket: String, input: [String: Any]) throws -> String {
        let process = Process()
        process.executableURL = helper
        process.arguments = ["claude"]
        process.environment = ["PERCH_SOCKET": socket, "HOME": NSTemporaryDirectory(), "TERM_PROGRAM": "ghostty"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: input))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: output, as: UTF8.self)
    }

    func testEventsArriveWithTerminalDetails() throws {
        let helper = try XCTUnwrap(helperURL, "build perch-hook first")
        let path = socketPath()
        let received = expectation(description: "event")
        let box = Box()
        let server = AgentSocketServer(path: path) { line, reply in
            box.message = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            reply.send(nil)
            received.fulfill()
        }
        try server.start()
        defer { server.stop() }

        let output = try runHelper(helper, socket: path, input: ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/x"])
        wait(for: [received], timeout: 5)
        XCTAssertEqual(output, "")
        XCTAssertEqual(box.message?["source"] as? String, "claude")
        XCTAssertEqual((box.message?["payload"] as? [String: Any])?["session_id"] as? String, "s1")
        XCTAssertEqual((box.message?["env"] as? [String: String])?["TERM_PROGRAM"], "ghostty")
    }

    func testPermissionDecisionComesBack() throws {
        let helper = try XCTUnwrap(helperURL, "build perch-hook first")
        let path = socketPath()
        let decision = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        let server = AgentSocketServer(path: path) { _, reply in
            // Answer a moment later, like a click in the notch.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { reply.send(Data(decision.utf8)) }
        }
        try server.start()
        defer { server.stop() }

        let output = try runHelper(helper, socket: path, input: ["hook_event_name": "PermissionRequest", "session_id": "s1", "tool_name": "Bash"])
        XCTAssertEqual(output.trimmingCharacters(in: .whitespacesAndNewlines), decision)
    }

    func testWithoutPerchTheHookStaysOutOfTheWay() throws {
        let helper = try XCTUnwrap(helperURL, "build perch-hook first")
        let start = Date()
        let output = try runHelper(helper, socket: socketPath(), input: ["hook_event_name": "PermissionRequest", "session_id": "s1"])
        XCTAssertEqual(output, "")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    private final class Box: @unchecked Sendable {
        var message: [String: Any]?
    }
}
