import AppKit
import Observation

/// Where the notch is on a screen. Screens without one get a zero-width "virtual notch" at the
/// top centre, as tall as the menu bar.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var midX: CGFloat
    var hasNotch: Bool

    init(screen: NSScreen) {
        let frame = screen.frame
        screenFrame = frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            notchWidth = frame.width - left.width - right.width
            notchHeight = screen.safeAreaInsets.top
            midX = frame.minX + left.width + notchWidth / 2
            hasNotch = true
        } else {
            notchWidth = 0
            notchHeight = max(frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
            midX = frame.midX
            hasNotch = false
        }
    }

    init(screenFrame: CGRect, notchWidth: CGFloat, notchHeight: CGFloat) {
        self.screenFrame = screenFrame
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        midX = screenFrame.midX
        hasNotch = notchWidth > 0
    }
}

/// Everything the collapsed notch shows about an agent, and nothing more: the badge redraws when
/// one of these changes, not on every hook event that touches the session.
struct AgentBadge: Equatable {
    var id: String
    var name: String
    /// Other agents working or waiting, shown as "+N".
    var others: Int
    var state: AgentSession.State
    var glance: AgentGlance
    var accessibilityLabel: String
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
    var isExpanded = false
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
        // An agent waiting for approval opens the notch by itself and keeps it open.
        if app.agents.pendingApproval != nil { return .expanded }
        if isExpanded { return .expanded }
        if app.prefs.notchShowsHUD, app.hud.current != nil { return .hud }
        if geometry.hasNotch, glanceSession != nil || (app.prefs.notchShowsBadge && badgeModule != nil) { return .badge }
        return .idle
    }

    /// The agent the collapsed notch shows: one waiting for you if any, else each busy agent in
    /// turn. It takes the badge's place while there is one.
    var glanceSession: AgentSession? {
        guard app.prefs.notchShowsAgentActivity else { return nil }
        let active = app.agents.activeSessions
        guard !active.isEmpty else { return nil }
        if let waiting = active.first(where: { $0.state == .waiting }) { return waiting }
        return active[glanceRotation % active.count]
    }

    /// What the collapsed notch shows for `glanceSession`.
    var glanceBadge: AgentBadge? {
        glanceSession.map { session in
            AgentBadge(
                id: session.id,
                name: displayName(of: session),
                others: otherActiveSessions,
                state: session.state,
                glance: session.badgeGlance,
                accessibilityLabel: "\(session.project): \(session.statusText)"
            )
        }
    }

    /// The name to show for `session`, told apart from others in the same folder.
    func displayName(of session: AgentSession) -> String {
        app.agents.displayNames[session.id] ?? session.project
    }

    /// Other agents working or waiting, shown as "+N".
    var otherActiveSessions: Int {
        max(0, app.agents.activeSessions.count - 1)
    }

    /// The module the badge is about: the first one that is on.
    var badgeModule: (any PerchModule)? {
        app.modules.first { $0.isOn }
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
        if glanceSession != nil { return 112 }
        if badgeModule?.timer?.isRunning == true { return 58 }
        return isRunningHot ? 50 : 32
    }

    /// How far a HUD extends on each side of the camera.
    static let baseHUDWing: CGFloat = 124

    /// A HUD's wings: the usual width, or for a finished agent as wide as its name needs (both
    /// sides match), up to `Done.maxWing`.
    var hudWing: CGFloat {
        guard let message = app.hud.current, message.isDone else { return Self.baseHUDWing }
        return Self.doneWing(for: message)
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
        static let statsTop: CGFloat = 8
        static let statsHeight: CGFloat = 18
        static let statsGap: CGFloat = 10
        /// Title line, description, then the duration track.
        /// The main switch in one line, then tiles for the others and StandBy.
        static let primaryHeight: CGFloat = 44
        static let controlsGap: CGFloat = 8
        static let tileHeight: CGFloat = 50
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
        static let maxCompactSessions = 3
        /// The line between the sessions and the switches, with its margins.
        static let sectionDivider: CGFloat = 13
    }

    /// The black body for `phase`, not counting the small curves at the top corners.
    func bodySize(for phase: Phase) -> CGSize {
        let width = geometry.notchWidth
        let height = geometry.notchHeight
        switch phase {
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
        // Also room for the widest done message, and the glow around it.
        let widestHUD = geometry.notchWidth + 2 * Done.maxWing + 2 * self.radii(for: .hud).top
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
        geometry.notchHeight + List.statsTop + List.statsHeight + List.statsGap
            + sessionsHeight + controlsHeight + readingsHeight + List.bottom
    }

    /// The main switch's line plus the tiles (the other switches, StandBy and Sleep).
    var controlsHeight: CGFloat {
        let tiles = app.secondary.count + 2
        let rows = CGFloat((tiles + List.tileColumns - 1) / List.tileColumns)
        return List.primaryHeight + List.controlsGap + rows * List.tileHeight + (rows - 1) * List.tileSpacing
    }

    /// The storage, memory and network tiles, and today's apps when they're open; nothing until
    /// the first reading.
    var readingsHeight: CGFloat {
        guard app.system.hasReadings else { return 0 }
        var height = List.readingsGap + List.tileHeight
        if app.traffic.showsApps {
            height += TrafficAppsList.height(appCount: app.traffic.today?.apps.count ?? 0)
        }
        return height
    }

    /// The agent sessions block, divider included; nothing when there are no sessions.
    var sessionsHeight: CGFloat {
        let sessions = app.agents.sessions
        guard let first = sessions.first else { return 0 }
        let compact = min(sessions.count - 1, List.maxCompactSessions)
        let hidden = sessions.count - 1 - compact
        var height = List.sessionCardHeight(for: first, listWidth: listWidth)
        height += CGFloat(compact) * (List.rowSpacing + List.rowHeight)
        if hidden > 0 { height += List.rowSpacing + List.moreRowHeight }
        return height + List.sectionDivider
    }
}
