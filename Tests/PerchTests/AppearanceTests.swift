import XCTest
@testable import Perch

final class AppearanceTests: XCTestCase {
    private func session(_ name: String, _ state: AgentSession.State, started: TimeInterval, active: TimeInterval) -> AgentSession {
        var session = AgentSession(id: name, agent: .claude, cwd: "/code/\(name)", state: state, startedAt: Date(timeIntervalSince1970: started), updatedAt: .now)
        session.orderedAt = Date(timeIntervalSince1970: active)
        return session
    }

    func testEachOrderSortsByItsOwnRule() {
        let sessions = [
            session("docs", .done, started: 30, active: 90),
            session("app", .working, started: 40, active: 80),
            session("login", .waiting, started: 10, active: 70),
            session("tests 10", .idle, started: 20, active: 60),
            session("tests 9", .idle, started: 5, active: 50),
        ]
        func order(_ order: SessionOrder) -> [String] { sessions.sorted { order.puts($0, above: $1) }.map(\.id) }
        XCTAssertEqual(order(.needsYou), ["login", "docs", "app", "tests 10", "tests 9"])
        XCTAssertEqual(order(.recent), ["docs", "app", "login", "tests 10", "tests 9"])
        XCTAssertEqual(order(.started), ["app", "docs", "tests 10", "login", "tests 9"])
        XCTAssertEqual(order(.name), ["app", "docs", "login", "tests 9", "tests 10"])
    }

    @MainActor
    func testARequestComesFirstInEveryOrder() throws {
        for order in SessionOrder.allCases {
            let prefs = Preferences(defaults: UserDefaults.forTest())
            prefs.sessionOrder = order
            let center = AgentCenter(prefs: prefs, hud: HUDCenter())
            center.simulate(["hook_event_name": "PermissionRequest", "session_id": "z", "cwd": "/code/zebra", "tool_name": "Bash"])
            center.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/ant", "prompt": "go"])
            XCTAssertEqual(center.sessions.first?.id, "claude:z", "\(order): only the first row has the buttons")
        }
    }

    func testOneThatWaitsIsNeverFoldedAway() {
        var sessions = (0..<6).map { session("\($0)", .working, started: 0, active: 0) }
        sessions.append(session("asks", .waiting, started: 0, active: 0))
        let listed = AgentCenter.listed(sessions, old: [], showsAll: false)
        XCTAssertEqual(listed.shown.map(\.id), ["0", "1", "2", "asks"])
        XCTAssertEqual(listed.hidden, 3)
    }

    @MainActor
    func testTheOldSwitchBecomesTheNewChoice() throws {
        let defaults = UserDefaults.forTest()
        XCTAssertEqual(Preferences(defaults: defaults).agentDisplay, .always)
        defaults.set(false, forKey: "notchShowsAgentActivity")
        XCTAssertEqual(Preferences(defaults: defaults).agentDisplay, .never)
        Preferences(defaults: defaults).agentDisplay = .events
        XCTAssertEqual(Preferences(defaults: defaults).agentDisplay, .events)
        defaults.set(5000.0, forKey: "notchWing")
        XCTAssertEqual(Preferences(defaults: defaults).notchWing, NotchWidth.range.upperBound)
    }

    @MainActor
    func testTheNotchShowsTheCharacterTheTextOrBoth() throws {
        let defaults = UserDefaults.forTest()
        let app = AppModel(defaults: defaults)
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), notchWidth: 185, notchHeight: 32)
        let model = NotchModel(app: app, geometry: geometry)
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/api", "prompt": "go"])
        XCTAssertEqual(model.glanceBadge?.parts, .both, "the default")
        XCTAssertEqual(model.glanceTurnDuration, 4)

        app.prefs.agentParts = .character
        app.prefs.notchShowsFullAgentText = true
        XCTAssertEqual(model.badgeWing, NotchModel.characterWing, "no room for text there isn't")
        XCTAssertLessThan(NotchModel.characterWing, NotchModel.shortAgentWing)
        app.prefs.notchShowsFullAgentText = false
        XCTAssertEqual(Preferences(defaults: defaults).agentParts, .character, "kept for the next launch")

        // Workers are characters, so without those they're counted in words.
        app.agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": "x", "agent_type": "Explore"])
        app.agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        app.prefs.agentParts = .text
        XCTAssertEqual(model.badgeWing, NotchModel.shortAgentWing)
        XCTAssertEqual(model.glanceBadge?.workers, 0)
        XCTAssertEqual(model.glanceBadge?.glance.text, "1 agent")
    }

    @MainActor
    func testALongNameKeepsItsTurnUntilItHasScrolledBy() throws {
        let app = AppModel(defaults: UserDefaults.forTest())
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), notchWidth: 185, notchHeight: 32)
        let model = NotchModel(app: app, geometry: geometry)
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/a-project-with-quite-a-long-name-of-its-own", "prompt": "go"])
        XCTAssertGreaterThan(model.glanceTurnDuration, 4)
        app.prefs.agentParts = .character
        XCTAssertEqual(model.glanceTurnDuration, 4)
    }

    @MainActor
    func testTheNotchShowsAgentsWhenYouChose() async throws {
        let app = AppModel(defaults: UserDefaults.forTest())
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), notchWidth: 185, notchHeight: 32)
        let model = NotchModel(app: app, geometry: geometry)
        app.prefs.agentEventSeconds = 1
        app.agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "cwd": "/code/a", "prompt": "go"])

        app.prefs.agentDisplay = .never
        XCTAssertNil(model.scene.shown)
        app.prefs.agentDisplay = .events
        XCTAssertNotNil(model.scene.shown, "it just started")
        try await Task.sleep(for: .seconds(1.3))
        XCTAssertNil(model.scene.shown, "back behind the notch while it works on")
        app.prefs.agentDisplay = .always
        XCTAssertNotNil(model.scene.shown)

        app.prefs.notchWing = 330
        XCTAssertEqual(model.badgeWing, NotchModel.shortAgentWing, "the width is for full text")
        app.prefs.notchShowsFullAgentText = true
        XCTAssertGreaterThan(model.badgeWing, 200)

        // The open notch leaves the system tiles to the menu until the disk or memory runs out.
        let gigabyte = ByteFormat.gigabyte
        func disk(free: Int64) -> StorageReading { StorageReading(total: 500 * gigabyte, available: free * gigabyte) }
        app.system.setPreview(storage: disk(free: 20), memory: nil)
        XCTAssertFalse(model.showsReadings)
        let short = model.expandedHeight
        app.system.setPreview(storage: disk(free: 5), memory: nil)
        XCTAssertTrue(model.showsReadings)
        XCTAssertGreaterThan(model.expandedHeight, short)
        app.system.setPreview(storage: disk(free: 20), memory: nil)
        app.prefs.notchShowsReadings = true
        XCTAssertTrue(model.showsReadings)
    }

    @MainActor
    func testTheStayAwakeDrawingFollowsTheSettings() {
        func preview(byHand: Bool = false, follows: Bool = true, servers: Bool = false, waiting: Bool = false) -> StayAwakePreview {
            StayAwakePreview(
                isOnByHand: byHand, followsAgents: follows, countsScripts: true, countsServers: servers, countsWaiting: waiting,
                graceMinutes: 5, lowBattery: 15, offWhenHot: true, offOnQuit: false
            )
        }
        func counted(_ preview: StayAwakePreview) -> [StayAwakePreview.Sample] { StayAwakePreview.Sample.allCases.filter(preview.counts) }
        XCTAssertEqual(counted(preview()), [.agent, .script])
        XCTAssertEqual(counted(preview(servers: true, waiting: true)), StayAwakePreview.Sample.allCases)
        XCTAssertEqual(counted(preview(follows: false, servers: true)), [])
        XCTAssertEqual(counted(preview(byHand: true)), [], "on until you turn it off, whatever goes on")
        XCTAssertEqual(preview(follows: false).title, "Sleeps as usual")
    }

    @MainActor
    func testSettingsGoBackAndForwardAndAreFoundByWhatTheyHold() {
        let navigation = SettingsNavigation()
        navigation.go(to: .notch)
        navigation.go(to: .agents)
        navigation.goBack()
        XCTAssertEqual(navigation.tab, .notch)
        navigation.goForward()
        XCTAssertEqual(navigation.tab, .agents)
        XCTAssertFalse(navigation.canGoForward)

        XCTAssertEqual(SettingsTab.allCases.filter { $0.matches("owl") }, [.notch])
        XCTAssertEqual(SettingsTab.allCases.filter { $0.matches("Update") }, [.general])
        XCTAssertEqual(Set(SettingsTab.groups.joined()), Set(SettingsTab.allCases), "every pane is in the sidebar")
    }
}
