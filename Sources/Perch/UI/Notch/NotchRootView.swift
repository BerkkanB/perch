import SwiftUI

private typealias Layout = NotchModel.List

/// The content inside the notch, laid out at its final size and centred under the camera.
/// The black shape itself is drawn by `NotchCanvasView` with Core Animation, which also masks
/// this view, so the content is revealed as the shape grows.
struct NotchRootView: View {
    @Environment(AppModel.self) private var app
    let model: NotchModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch model.contentPhase {
        case .badge?:
            if let badge = model.glanceBadge {
                // Updated in place from one agent to the next: their turns cross-fade inside.
                AgentWings(
                    badge: badge,
                    turn: BadgeTurn(sessionID: badge.id, rotation: model.glanceRotation),
                    wing: model.badgeWing,
                    notchWidth: model.geometry.notchWidth
                )
                .equatable()
                .frame(size: model.bodySize(for: .badge))
                .transition(.opacity)
            } else if model.showsSetupBadge {
                SetupWings(wing: model.badgeWing, notchWidth: model.geometry.notchWidth)
                    .frame(size: model.bodySize(for: .badge))
                    .transition(.opacity)
            } else if let module = model.badgeModule {
                BadgeWings(module: module, model: model)
                    .frame(size: model.bodySize(for: .badge))
                    .transition(.opacity)
            }
        case .hud?:
            let scene = model.scene
            if let message = scene.message, message.isDone {
                DoneWings(
                    message: message, others: scene.others, othersNeedYou: scene.othersNeedYou,
                    notchWidth: model.geometry.notchWidth, wing: model.hudWing
                )
                    .frame(size: model.bodySize(for: .hud))
                    .id(message.id)
                    .transition(Motion.reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity,
                        removal: .opacity
                            .combined(with: .scale(scale: 0.82, anchor: .top))
                            .combined(with: .modifier(active: Blurred(radius: 5), identity: Blurred(radius: 0)))
                    ))
            } else if let message = scene.message {
                HUDWings(message: message, notchWidth: model.geometry.notchWidth)
                    .frame(size: model.bodySize(for: .hud))
                    .id(message.id)
                    .transition(.opacity)
            }
        case .expanded?:
            Group {
                if let session = model.requestingSession {
                    NotchRequestContent(model: model, session: session)
                } else {
                    NotchListContent(model: model)
                }
            }
                .frame(size: model.bodySize(for: .expanded))
                .transition(Motion.reduceMotion ? .opacity : .opacity
                    .combined(with: .scale(scale: 0.97, anchor: .top))
                    .combined(with: .modifier(active: Blurred(radius: 6), identity: Blurred(radius: 0))))
        case .idle?, nil:
            EmptyView()
        }
    }
}

private extension View {
    func frame(size: CGSize) -> some View {
        frame(width: size.width, height: size.height)
    }
}

/// Blur as a transition, for content settling into focus as the notch opens.
private struct Blurred: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content.blur(radius: radius)
    }
}

/// The open notch: readings, the agents, the switches, then storage and memory.
private struct NotchListContent: View {
    @Environment(AppModel.self) private var app
    let model: NotchModel

    var body: some View {

        VStack(spacing: 0) {
            Color.clear.frame(height: model.geometry.notchHeight)

            StatsLine(isBrief: true, onSettings: app.openSettings)
                .frame(height: Layout.statsHeight)
                .padding(.top, Layout.statsTop)
                .padding(.horizontal, Layout.rowInset)
                .padding(.bottom, Layout.statsGap)

            if let update = app.updates.offered {
                UpdateRow(update: update)
                SectionDivider()
            }
            if app.needsSetup {
                SetupSection()
                SectionDivider()
            }

            AgentsSection()

            ControlsSection(isCompact: true)

            if model.showsReadings {
                SystemReadings(onlyCritical: !app.prefs.notchShowsReadings)
                    .padding(.top, Layout.readingsGap)
            }
            OpenDetails(showsTraffic: app.prefs.notchShowsReadings)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.panelInset)
        .environment(\.agentListWidth, model.listWidth)
    }
}

/// The notch opened by itself because an agent asks something: only that session and what it
/// wants, not the whole list.
private struct NotchRequestContent: View {
    let model: NotchModel
    let session: AgentSession

    var body: some View {
        AgentSessionCard(session: session, name: model.displayName(of: session))
            .frame(height: Layout.sessionCardHeight(for: session, listWidth: model.listWidth), alignment: .top)
            .padding(.top, model.geometry.notchHeight + Layout.requestTop)
            .padding(.horizontal, Layout.panelInset)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(\.agentListWidth, model.listWidth)
            .environment(\.takesApprovalShortcuts, true)
    }
}

/// The agent sessions and what they left running, with the line under them; nothing when there
/// are neither.
struct AgentsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let hasSessions = !app.agents.sessions.isEmpty
        let leftovers = app.agents.leftovers

        if hasSessions || !leftovers.isEmpty {
            if hasSessions { AgentSessionList() }
            if !leftovers.isEmpty { LeftoversRow(shells: leftovers) }
            SectionDivider()
        }
    }
}

/// The thin line between the agent sessions and the switches.
struct SectionDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, NotchModel.List.rowInset)
            .padding(.vertical, (NotchModel.List.sectionDivider - 1) / 2)
    }
}

/// The notch a little wider while a module is on: its symbol (and a thermometer when the Mac
/// runs hot) left of the camera; on the right, the time left when a timer is set, else a dot. Both sides are
/// the same width. Nothing shows below the notch.
private struct BadgeWings: View {
    let module: any PerchModule
    let model: NotchModel

    var body: some View {
        let wing = model.badgeWing

        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: module.symbol)
                    .foregroundStyle(module.tint)
                if model.isRunningHot {
                    Image(systemName: "thermometer.high")
                        .foregroundStyle(heatColor)
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(width: wing)

            Spacer(minLength: model.geometry.notchWidth)

            Group {
                if let timer = module.timer, timer.isRunning {
                    CountdownLabel(timer: timer, style: .tight)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(module.tint)
                } else {
                    // Balances the symbol on the left when there is no time to show.
                    Circle()
                        .fill(module.tint)
                        .frame(width: 6, height: 6)
                }
            }
            .transition(.opacity)
            .frame(width: wing)
        }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: wing)
        .animation(.easeInOut(duration: 0.2), value: model.isRunningHot)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    private var heatColor: Color {
        model.isCriticallyHot ? Palette.danger : Palette.stayAwake
    }

    private var accessibilityText: String {
        var text = "\(module.title) is on"
        if model.isRunningHot { text += ", Mac is running hot" }
        return text
    }
}

/// What an agent is doing, beside the camera: its manager (see `AgentCharacter`) in its state
/// color, the project and "+N" when more agents are busy on the left; a symbol and the file or
/// command on the right ("✎ middleware.ts"), or its workers once only they are busy. Both sides
/// are the same width.
///
/// Text that doesn't fit scrolls. With `notchShowsFullAgentText` on it has more room, and an agent
/// that keeps a task list shows that: what it's about to do on the left, the step it's on and the
/// next ones on the right. `AgentParts` leaves out the character or all of the text.
///
/// It changes every few seconds while agents work, so the changes play in Core Animation: the
/// next agent's turn cross-fades the name and the right wing (the manager stays), and a new
/// glance cross-fades the text and replaces the symbol.
private struct AgentWings: View, Equatable {
    let badge: AgentBadge
    let turn: BadgeTurn
    let wing: CGFloat
    let notchWidth: CGFloat

    private typealias Wing = NotchModel.AgentWing

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Wing.spacing) {
                if badge.parts.showsCharacter {
                    AgentMark(.manager(badge.state), size: .notch)
                }
                if badge.parts.showsText {
                    LayerCrossfade(key: turn, fade: BadgeTurn.fade) {
                        HStack(spacing: Wing.spacing) {
                            badge.title
                            OthersCount(count: badge.others, needYou: badge.othersNeedYou)
                        }
                    }
                }
            }
            .padding(.leading, Wing.leading)
            .padding(.trailing, Wing.cameraGap)
            .frame(width: wing, alignment: .leading)

            Spacer(minLength: notchWidth)

            if !badge.parts.showsText {
                // The black shape is centered on the camera, so this side is as wide.
                Color.clear.frame(width: wing)
            } else if let steps = badge.stepLine {
                LayerCrossfade(key: turn, fade: BadgeTurn.fade) {
                    steps.frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.leading, 8)
                .padding(.trailing, 14)
                .frame(width: wing)
            } else if badge.workers + badge.scripts > 0 {
                WorkerRow(count: badge.workers, scripts: badge.scripts)
                    .padding(.trailing, 12)
                    .frame(width: wing, alignment: .trailing)
            } else {
                GlanceWing(turn: turn, glance: badge.glance, color: badge.state.color)
                    .frame(width: wing)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(badge.accessibilityLabel)
    }
}

/// "+2": the other agents that work or wait, in orange when one of them needs you.
private struct OthersCount: View {
    let count: Int
    let needYou: Bool

    var body: some View {
        if count > 0 {
            Text("+\(count)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(needYou ? AgentSession.State.waiting.color : Ink.tertiary)
                .fixedSize()
        }
    }
}

/// "☀ Stay Awake ··· on 1h", split around the camera.
private struct HUDWings: View {
    let message: HUDMessage
    let notchWidth: CGFloat

    @State private var appeared = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: message.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(message.tint)
                    .symbolEffect(.bounce, value: appeared)
                Text(message.title)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(width: NotchModel.baseHUDWing, alignment: .leading)

            Spacer(minLength: notchWidth)

            Text(message.value.lowercased())
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(message.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.trailing, 14)
                .frame(width: NotchModel.baseHUDWing, alignment: .trailing)
        }
        .onAppear { appeared = true }
    }
}

/// An agent finished: "✓ auth-service" left of the camera, "Done 4m" right of it. The tick pops
/// in and draws itself while the name and "Done" slide out from the camera, sharpening as they
/// arrive; leaving, everything draws back into the camera.
private struct DoneWings: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: HUDMessage
    let others: Int
    let othersNeedYou: Bool
    let notchWidth: CGFloat
    let wing: CGFloat

    @State private var appeared = false

    private typealias Done = NotchModel.Done

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Done.tickGap) {
                DoneTick(tint: message.tint, size: Done.tickSize)
                HStack(spacing: NotchModel.AgentWing.spacing) {
                    MarqueeText(message.title, color: Ink.primary, size: Done.titleSize, weight: .semibold)
                    OthersCount(count: others, needYou: othersNeedYou)
                }
                .modifier(emerging(from: -1, delay: 0.06))
            }
            .padding(.leading, Done.edgePadding)
            .frame(width: wing, alignment: .leading)

            Spacer(minLength: notchWidth)

            HStack(alignment: .firstTextBaseline, spacing: Done.valueGap) {
                Text(message.value)
                    .font(.system(size: Done.valueSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(message.tint)
                if let detail = message.detail {
                    Text(detail)
                        .font(.system(size: Done.valueSize, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Ink.secondary)
                }
            }
            .lineLimit(1)
            // As the check finishes drawing.
            .modifier(emerging(from: 1, delay: 0.24))
            .padding(.trailing, Done.edgePadding)
            .frame(width: wing, alignment: .trailing)
        }
        .onAppear { appeared = true }
    }

    /// Slides in from the camera's side (`side` -1 for the left wing, 1 for the right), out of a
    /// light blur.
    private func emerging(from side: CGFloat, delay: Double) -> Emerging {
        Emerging(isIn: appeared || reduceMotion, offset: -side * 12, animation: .smooth(duration: 0.5).delay(delay))
    }
}

private struct Emerging: ViewModifier {
    let isIn: Bool
    let offset: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isIn ? 1 : 0)
            .offset(x: isIn ? 0 : offset)
            .blur(radius: isIn ? 0 : 4)
            .animation(animation, value: isIn)
    }
}
