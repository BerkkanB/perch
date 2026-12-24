import AppKit
import Observation

/// Where the notch is on a screen. Screens without one get a virtual notch at the top centre, as
/// tall as the menu bar, which Perch draws only while it has something to show.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var midX: CGFloat
    /// Drawn by Perch, with no camera behind it.
    var isVirtual: Bool

    static let virtualWidth: CGFloat = 180

    init(screen: NSScreen) {
        let frame = screen.frame
        screenFrame = frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            notchWidth = frame.width - left.width - right.width
            notchHeight = screen.safeAreaInsets.top
            midX = frame.minX + left.width + notchWidth / 2
            isVirtual = false
        } else {
            notchWidth = Self.virtualWidth
            notchHeight = max(frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
            midX = frame.midX
            isVirtual = true
        }
    }

    init(screenFrame: CGRect, notchWidth: CGFloat, notchHeight: CGFloat, isVirtual: Bool = false) {
        self.screenFrame = screenFrame
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        midX = screenFrame.midX
        self.isVirtual = isVirtual
    }
}

/// Everything the collapsed notch shows about an agent, and nothing more: the badge redraws when
/// one of these changes, not on every hook event that touches the session.
struct AgentBadge: Equatable {
    var id: String
    var name: String
    /// Other agents working or waiting, shown as "+N".
    var others: Int
    /// One of those needs you, which turns "+N" orange.
    var othersNeedYou = false
    var state: AgentSession.State
    var glance: AgentGlance
    var parts = AgentParts.both
    /// What it's about to do, in its own words, shown instead of the name.
    var intro: String?
    /// The step it's on and the ones after it, shown instead of the glance.
    var steps: [String] = []
    /// Subagents still running once its turn is over, shown as workers instead of the glance.
    var workers = 0
    /// And its background scripts.
    var scripts = 0
    var accessibilityLabel: String

    /// The left wing's text.
    var title: MarqueeText {
        MarqueeText(runs: [.init(text: intro ?? name, color: Ink.primary)], weight: .medium)
    }

    /// The right wing's: the current step in the state color, the rest dimmed.
    var stepLine: MarqueeText? {
        guard let current = steps.first else { return nil }
        return MarqueeText(runs: [.init(text: current, color: state.color)] + steps.dropFirst().map {
            .init(text: "   ·   \($0)", color: Ink.secondary)
        })
    }
}

/// The notch's state. `targetPhase` is what it should show; `NotchController` animates the
/// black shape toward it in stages and sets `contentPhase` once the shape has room for it.
@MainActor
@Observable
final class NotchModel {
    enum Phase: Equatable {
        /// Hidden inside the hardware notch.
        case idle
        /// The notch a little wider while a module is on, with its symbol beside the camera.
        case badge
        /// Wider wings for a moment after a change.
        case hud
        /// The open list, on hover or click.
        case expanded
    }

    var geometry: NotchGeometry
    /// The notch's display shows an app in full screen.
    var isOverFullScreen = false
    var isExpanded = false
    /// The session whose request opened the notch by itself, which then shows only that. It stays
    /// set while the notch closes, so the content doesn't change on its way out.
    private(set) var requestingSessionID: String?

    var requestingSession: AgentSession? {
        requestingSessionID.flatMap { id in app.agents.sessions.first { $0.id == id } }
    }

    /// Called whenever the notch opens or stays open.
    func updateRequestingSession() {
        // The request on screen stays until it's answered or put off: another one taking its place
        // under the pointer could get the click.
        let current = requestingSession?.approval?.isPutOff == false
        let id = isExpanded ? nil : current ? requestingSessionID : app.agents.openingApproval?.id
        if id != requestingSessionID { requestingSessionID = id }
    }

    /// Pins a phase, for screenshots and demos.
    var forcedPhase: Phase?

    /// Advances every few seconds while several agents are busy, so the collapsed notch takes
    /// turns showing each of them.
    var glanceRotation = 0

    /// The content inside the shape. `nil` while the shape is moving between sizes.
    var contentPhase: Phase?

    @ObservationIgnored private let app: AppModel

    init(app: AppModel, geometry: NotchGeometry) {
        self.app = app
        self.geometry = geometry
    }

    var targetPhase: Phase {
        if let forcedPhase { return forcedPhase }
        // An agent waiting for approval opens the notch by itself and keeps it open, until you
        // answer or put it off.
        if app.agents.openingApproval != nil { return .expanded }
        if isExpanded { return .expanded }
        if isKeptOut { return .idle }
        let scene = scene
        if scene.message != nil { return .hud }
        if scene.shown != nil { return .badge }
        // Only what you're choosing, not what else would be there.
        if app.showcaseTurn != nil { return .idle }
        return showsSetupBadge || (app.prefs.notchShowsBadge && badgeModule != nil) ? .badge : .idle
    }

    /// What the closed notch says about agents. Everything below reads it from here.
    var scene: NotchScene {
        if let turn = app.showcaseTurn { return .showcase(turn: turn, display: app.prefs.agentDisplay) }
        return NotchScene(.init(
            sessions: app.agents.sessions, news: app.hud.news, rotation: glanceRotation,
            display: app.prefs.agentDisplay, showsMessages: app.prefs.notchShowsHUD
        ))
    }

    /// A virtual notch would cover part of a full-screen app, such as a video. A real one is there
    /// anyway. Only an agent's request still opens it.
    var isKeptOut: Bool {
        geometry.isVirtual && isOverFullScreen && app.prefs.notchHidesInFullScreen
    }

    /// Whether the closed notch shows `news`.
    func canShow(_ news: News) -> Bool {
        !isKeptOut && (news.message == nil || app.prefs.notchShowsHUD)
    }

    /// The light under the closed notch. Empty when it's off.
    var light: [NotchLightPart] {
        guard app.prefs.notchLight != .off, !isKeptOut else { return [] }
        return app.isPreviewingNotchLight ? NotchLightPart.sample : scene.light
    }

    /// The collapsed notch asks you to finish setting Perch up, or says a new version is out, while
    /// no agent has anything to show.
    var showsSetupBadge: Bool {
        (app.needsSetup || app.updates.showsBadge) && scene.shown == nil
    }

    /// The session the collapsed notch shows, when `offset` points right of its middle: anywhere on
    /// the right wing, where what it does or asks is.
    func sessionShown(at offset: CGFloat) -> AgentSession? {
        guard offset > geometry.notchWidth / 2, app.showcaseTurn == nil else { return nil }
        return scene.shown?.session
    }

    /// What the collapsed notch shows for the scene's session.
    var glanceBadge: AgentBadge? {
        let scene = scene
        return scene.shown.map { shown in
            let session = shown.session
            let full = app.prefs.notchShowsFullAgentText
            let parts = app.prefs.agentParts
            // Without owls the glance counts them: "2 agents, 1 script".
            let showsWorkers = shown.state == .background && app.prefs.agentLook == .owls && parts.showsCharacter
            // Only while it works: needing you matters more than the plan.
            let plan = full && shown.state == .working ? session.plan : nil
            var glance = session.badgeGlance(as: shown.state)
            if !full, shown.state == .waiting, session.openQuestion != nil { glance.text = "asks you" }
            // The short name is the project, as titles rarely fit.
            let shortNames = full ? [:] : AgentCenter.displayNames(for: app.agents.sessions, usingTitles: false)
            return AgentBadge(
                id: session.id,
                name: shortNames[session.id] ?? displayName(of: session),
                others: scene.others,
                othersNeedYou: scene.othersNeedYou,
                state: shown.state,
                glance: glance,
                parts: parts,
                intro: plan?.intro,
                steps: plan?.remaining.map(\.text) ?? [],
                workers: showsWorkers ? session.background.agents.count : 0,
                scripts: showsWorkers ? session.background.shells.count : 0,
                accessibilityLabel: "\(session.project): \(session.statusText(as: shown.state))"
            )
        }
    }

    /// The name to show for `session`, told apart from others in the same folder.
    func displayName(of session: AgentSession) -> String {
        app.agents.displayNames[session.id] ?? session.project
    }

    /// The module the badge is about: the first one that is on. Not Stay Awake while it only
    /// follows agents that are to stay behind the notch: its sun would sit there all the time.
    var badgeModule: (any PerchModule)? {
        app.modules.first { module in
            guard module.isOn else { return false }
            return app.prefs.agentDisplay == .always || module.id != app.stayAwake.id || !app.stayAwake.isOnForAgents
        }
    }

    /// macOS reports the Mac as hot or very hot (the levels the heat guard acts on).
    var isRunningHot: Bool {
        let state = app.power.thermalState
        return state == .serious || state == .critical
    }

    var isCriticallyHot: Bool {
        app.power.thermalState == .critical
    }

    // MARK: Layout

    /// How far the badge extends on each side of the camera. Both sides always match, sized for
    /// the fuller one: the symbol (and a thermometer when hot) on the left, time left on the right.
    var badgeWing: CGFloat {
        let scene = scene
        if let shown = scene.shown {
            guard app.prefs.agentParts.showsText else { return Self.characterWing }
            guard app.prefs.notchShowsFullAgentText else { return Self.shortAgentWing + Self.othersRoom(scene.others) }
            let hasMuchToSay = shown.state == .working ? shown.session.plan != nil : shown.session.openQuestion != nil
            let wing = hasMuchToSay ? planWing : agentWing
            return wing + Self.othersRoom(scene.others)
        }
        if showsSetupBadge { return app.needsSetup ? 160 : Self.shortAgentWing }
        if badgeModule?.timer?.isRunning == true { return 58 }
        return isRunningHot ? 50 : 32
    }

    /// The usual width: longer text scrolls, so the notch leaves the menu bar its room.
    static let shortAgentWing: CGFloat = 112
    /// Just the character, with the same margins it has beside text.
    static let characterWing = AgentWing.leading + AgentCharacter.size.width + AgentWing.cameraGap

    /// The left wing's sizes, shared with `AgentWings`.
    enum AgentWing {
        static let leading: CGFloat = 14
        static let spacing: CGFloat = 7
        /// Kept clear beside the camera.
        static let cameraGap: CGFloat = 8
    }
    /// With full text on: room for an agent's intro and steps to scroll through, as wide as you set it.
    var planWing: CGFloat { app.prefs.notchWing }
    /// With full text on but only a name and a word or two to show: 160 at the standard width.
    var agentWing: CGFloat { max(Self.shortAgentWing, (planWing * 160 / NotchWidth.standard).rounded()) }

    /// What "+2" takes beside the text: the notch gets that much wider, so the text keeps its room.
    static func othersRoom(_ others: Int) -> CGFloat {
        guard others > 0 else { return 0 }
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        return ceil(("+\(others)" as NSString).size(withAttributes: [.font: font]).width) + 7
    }

    /// How long the badge stays with the agent it shows before the next one's turn: long enough
    /// to read its text once, as it scrolls.
    var glanceTurnDuration: TimeInterval {
        guard let badge = glanceBadge, badge.parts.showsText else { return 4 }
        typealias Wing = AgentWing
        let margins = Wing.leading + Wing.cameraGap
        let character = badge.parts.showsCharacter ? AgentCharacter.size.width + Wing.spacing : 0
        let title = badge.title.roundDuration(in: badgeWing - margins - character - Self.othersRoom(badge.others))
        // What it's at changes more often than turns do, so only its steps are waited for.
        let steps = badge.stepLine?.roundDuration(in: badgeWing - margins) ?? 0
        return min(max(4, title, steps), 30)
    }

    /// How far a HUD extends on each side of the camera.
    static let baseHUDWing: CGFloat = 124

    /// A HUD's wings: the usual width, or for a finished agent as wide as its name needs (both
    /// sides match), up to `Done.maxWing`.
    var hudWing: CGFloat {
        let scene = scene
        guard let message = scene.message, message.isDone else { return Self.baseHUDWing }
        return Self.doneWing(for: message) + Self.othersRoom(scene.others)
    }

    /// The finished-agent HUD's sizes, shared with `DoneWings`.
    enum Done {
        static let tickSize: CGFloat = 18
        static let tickGap: CGFloat = 8
        static let titleSize: CGFloat = 13.5
        static let valueSize: CGFloat = 13
        static let valueGap: CGFloat = 5
        static let edgePadding: CGFloat = 14
        /// Kept clear beside the camera.
        static let cameraGap: CGFloat = 8
        static let maxWing: CGFloat = 190
    }

    static func doneWing(for message: HUDMessage) -> CGFloat {
        func width(_ text: String, _ font: NSFont) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        func rounded(_ weight: NSFont.Weight) -> NSFont {
            let font = NSFont.systemFont(ofSize: Done.valueSize, weight: weight)
            return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: Done.valueSize) } ?? font
        }
        let title = NSFont.systemFont(ofSize: Done.titleSize, weight: .semibold)
        let left = Done.edgePadding + Done.tickSize + Done.tickGap + width(message.title, title) + Done.cameraGap
        var right = Done.edgePadding + width(message.value, rounded(.semibold)) + Done.cameraGap
        if let detail = message.detail {
            right += Done.valueGap + width(detail, rounded(.regular))
        }
        return min(max(baseHUDWing, ceil(max(left, right))), Done.maxWing)
    }
    nonisolated static let expandedWidth: CGFloat = 500
    static let shadowPadding: CGFloat = 26

    /// The open list's vertical rhythm, shared with `NotchListContent`.
    enum List {
        /// Above the one session shown when an agent's request opens the notch.
        static let requestTop: CGFloat = 4
        static let statsTop: CGFloat = 8
        static let statsHeight: CGFloat = 18
        static let statsGap: CGFloat = 10
        /// Title line, description, then the duration track.
        /// The main switch in one line, then tiles for the others and StandBy.
        static let primaryHeight: CGFloat = 44
        static let controlsGap: CGFloat = 8
        static let tileHeight: CGFloat = 50
        /// The switches in the notch, without their second line.
        static let compactTileHeight: CGFloat = 34
        static let tileSpacing: CGFloat = 8
        static let tileColumns = 3
        /// The storage, memory and network tiles under the switches.
        static let readingsGap: CGFloat = 8
        static let trackHeight: CGFloat = 32
        static let rowHeight: CGFloat = 40
        static let rowSpacing: CGFloat = 2
        static let bottom: CGFloat = 14
        static let panelInset: CGFloat = 12
        static let rowInset: CGFloat = 14

        // Coding agent sessions, above the switches. The written-out session's height, with its
        // approval or questions, is measured in AgentRows.swift.
        static let approvalButtonsHeight: CGFloat = 28
        static let moreRowHeight: CGFloat = 24
        /// The line between the sessions and the switches, with its margins.
        static let sectionDivider: CGFloat = 13
    }

    /// The black body for `phase`, not counting the small curves at the top corners.
    func bodySize(for phase: Phase) -> CGSize {
        let width = geometry.notchWidth
        let height = geometry.notchHeight
        switch phase {
        case .idle where geometry.isVirtual:
            // Out of sight above the screen's edge, unless the light needs a notch to shine under.
            return CGSize(width: width, height: light.isEmpty ? 0 : height)
        case .idle:
            // A little smaller than the real notch so no black edge ever shows around it.
            return CGSize(width: max(0, width - 10), height: max(0, height - 2))
        case .badge:
            return CGSize(width: width + 2 * badgeWing, height: height)
        case .hud:
            return CGSize(width: width + 2 * hudWing, height: height)
        case .expanded:
            return CGSize(width: openWidth, height: expandedHeight)
        }
    }

    /// A virtual notch with nothing to show: only the screen's top edge notices the pointer, so the
    /// menu bar under it stays clickable.
    var isHidden: Bool {
        geometry.isVirtual && targetPhase == .idle && light.isEmpty
    }

    func radii(for phase: Phase) -> (top: CGFloat, bottom: CGFloat) {
        switch phase {
        case .idle: (0, 8)
        case .badge, .hud: (6, 14)
        case .expanded: (10, 24)
        }
    }

    /// The fixed size of the panel: room for the open notch and its shadow. The panel never moves
    /// or resizes, so the shape always grows out of the centre and shrinks back into it.
    var canvasSize: CGSize {
        let open = bodySize(for: .expanded)
        let radii = radii(for: .expanded)
        // Also room for the widest wings, an agent's plan or a done message, and the glow around it.
        let widestWing = max(Done.maxWing, planWing) + Self.othersRoom(99)
        let widestHUD = geometry.notchWidth + 2 * widestWing + 2 * self.radii(for: .hud).top
        let width = max(open.width + 2 * radii.top, widestHUD)
        return CGSize(width: width + 2 * Self.shadowPadding, height: open.height + Self.shadowPadding)
    }

    var openWidth: CGFloat {
        max(Self.expandedWidth, geometry.notchWidth + 260)
    }

    /// The width of the rows inside the open notch.
    var listWidth: CGFloat {
        openWidth - 2 * List.panelInset
    }

    var expandedHeight: CGFloat {
        if let session = requestingSession {
            return geometry.notchHeight + List.requestTop + List.sessionCardHeight(for: session, listWidth: listWidth) + List.bottom
        }
        return geometry.notchHeight + List.statsTop + List.statsHeight + List.statsGap
            + setupHeight + sessionsHeight + controlsHeight + readingsHeight + List.bottom
    }

    /// The setup card while there's something to set up and the line about a new version, each
    /// with its divider.
    var setupHeight: CGFloat {
        (app.needsSetup ? SetupSection.height(app: app) + List.sectionDivider : 0)
            + (app.updates.offered != nil ? List.rowHeight + List.sectionDivider : 0)
    }

    /// The main switch's line plus the tiles (the other switches, StandBy and Sleep).
    var controlsHeight: CGFloat {
        let tiles = app.secondary.count + 2
        let rows = CGFloat((tiles + List.tileColumns - 1) / List.tileColumns)
        return List.primaryHeight + List.controlsGap + rows * List.compactTileHeight + (rows - 1) * List.tileSpacing
    }

    /// The storage, memory and network tiles: all of them if you want them here, otherwise only
    /// what is about to run out. The menu always has them.
    var showsReadings: Bool {
        app.prefs.notchShowsReadings ? app.system.hasReadings : app.system.isCritical
    }

    /// Those tiles, and the details open under them.
    var readingsHeight: CGFloat {
        (showsReadings ? List.readingsGap + List.tileHeight : 0)
            + OpenDetails.height(app: app, showsTraffic: app.prefs.notchShowsReadings)
    }

    /// The agent sessions block, divider included; nothing when there are no sessions.
    var sessionsHeight: CGFloat {
        let (sessions, hidden) = app.agents.listedSessions()
        let leftovers = app.agents.leftovers.isEmpty ? 0 : List.rowHeight
        guard let first = sessions.first else { return leftovers > 0 ? leftovers + List.sectionDivider : 0 }
        var height = List.sessionCardHeight(for: first, listWidth: listWidth)
        height += CGFloat(sessions.count - 1) * (List.rowSpacing + List.rowHeight)
        if hidden > 0 || app.agents.showsAllSessions { height += List.rowSpacing + List.moreRowHeight }
        return height + leftovers + List.sectionDivider
    }
}
