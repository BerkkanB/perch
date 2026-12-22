import LocalAuthentication
import SwiftUI

/// Where StandBy's content is in its entrance or exit. `StandByController` moves it along; every
/// window of one StandBy shares it.
@MainActor
@Observable
final class StandByPresentation {
    enum Phase {
        /// Drawn but not in yet: a little small, blurred and clear.
        case entering
        case shown
        /// On its way out: zooming toward you and fading.
        case leaving
    }

    var phase: Phase = .entering
    /// How long the content waits for the black to fade in before it comes in.
    var delay: Double = 0.15
    /// Listening for a touch of the Touch ID sensor; nil when it isn't.
    var touchID: LAContext?
    /// The password field shows, inside StandBy, so nothing ever has to come above it.
    var asksPassword = false
    var isCheckingPassword = false
    /// Wrong passwords so far, to shake the field.
    var wrongPasswords = 0
}

/// StandBy's screen: a large clock and the date with a line of readings on the left, the coding
/// agents on the right. Every screen shows it.
struct StandByView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presentation: StandByPresentation
    let listensForTouch: Bool
    let requiresAuth: Bool
    let onDismiss: () -> Void
    var onPassword: (String) -> Void = { _ in }

    @State private var showsHint = false
    @State private var hintTask: Task<Void, Never>?

    private static let agentsWidth: CGFloat = 520

    var body: some View {
        ZStack {
            Color.black
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            Group {
                HStack(alignment: .center, spacing: 72) {
                    clock
                        .frame(maxWidth: .infinity, alignment: .leading)
                    agents
                        .frame(width: Self.agentsWidth)
                        .environment(\.agentListWidth, Self.agentsWidth)
                        .modifier(Entrance(presentation: presentation, step: 1, rise: 16))
                }
                .padding(.horizontal, 88)
                // On the way out everything zooms together, from the middle of the screen.
                .scaleEffect(presentation.phase == .leaving && !reduceMotion ? 1.06 : 1)
                .animation(reduceMotion ? Motion.reduced : Motion.standbyOut, value: presentation.phase == .leaving)

                // Never seen, but it has to be in the window: it's what keeps the system's dialog
                // away while the sensor listens.
                if listensForTouch, let touchID = presentation.touchID {
                    TouchIDView(context: touchID)
                        .fixedSize()
                        .id(ObjectIdentifier(touchID))
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if listensForTouch, presentation.asksPassword {
                    PasswordPanel(presentation: presentation, onSubmit: onPassword)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                VStack {
                    Spacer()
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.tertiary)
                        .opacity(showsHint && presentation.phase == .shown && !presentation.asksPassword ? 1 : 0)
                        .padding(.bottom, lacksAccess ? 10 : 40)
                    if lacksAccess {
                        Label("Accessibility isn't allowed, so some keys and gestures can get past StandBy. Allow it in Perch's Settings, under Permissions.", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.stayAwake.opacity(0.75))
                            .opacity(presentation.phase == .shown ? 1 : 0)
                            .padding(.bottom, 22)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: presentation.asksPassword)
        .environment(\.colorScheme, .dark)
        .environment(\.agentsInteractive, !requiresAuth)
        .onContinuousHover { _ in revealHint() }
    }

    /// It's meant to hold, but can't stop every key and gesture. The other permissions change
    /// nothing here.
    private var lacksAccess: Bool { requiresAuth && !app.inputBlockingAllowed }

    private var hint: String {
        guard requiresAuth else { return "Click or press a key to close" }
        return presentation.touchID == nil
            ? "Click or press a key, then use Touch ID or your password to close"
            : "Touch the Touch ID sensor to close, or press a key to use your password"
    }
}

/// Your Mac password, asked inside StandBy. Touch ID keeps listening while it shows; Escape or
/// half a minute untouched puts it away.
private struct PasswordPanel: View {
    let presentation: StandByPresentation
    let onSubmit: (String) -> Void

    @State private var password = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: presentation.touchID == nil ? "lock.fill" : "touchid")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Ink.secondary)
            Text(presentation.touchID == nil ? "Enter your password to close StandBy" : "Touch ID or your password to close StandBy")
                .font(.system(size: 14))
                .foregroundStyle(Ink.secondary)
            SecureField("Password", text: $password)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(width: 260)
                .background(.white.opacity(0.1), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                .focused($isFocused)
                .disabled(presentation.isCheckingPassword)
                .onSubmit {
                    guard !password.isEmpty else { return }
                    onSubmit(password)
                }
                .modifier(Shake(animatableData: CGFloat(presentation.wrongPasswords)))
                .animation(.linear(duration: 0.4), value: presentation.wrongPasswords)
        }
        .padding(28)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.08)))
        .onAppear { isFocused = true }
        .onChange(of: presentation.wrongPasswords) {
            password = ""
            isFocused = true
        }
        .onChange(of: presentation.isCheckingPassword) { isFocused = !presentation.isCheckingPassword }
    }
}

/// Shakes sideways each time the count of wrong passwords goes up.
private struct Shake: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 6), y: 0))
    }
}

extension StandByView {

    private var clock: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 168, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Ink.primary)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.6), value: context.date)
                    Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(.system(size: 26))
                        .foregroundStyle(Ink.secondary)
                }
            }
            .modifier(Entrance(presentation: presentation, step: 0, scale: 0.94))
            StatsLine(fontSize: 16)
                .padding(.top, 28)
                .fixedSize()
                .modifier(Entrance(presentation: presentation, step: 2, rise: 10))
        }
    }

    private var agents: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AGENTS")
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Ink.tertiary)
                .padding(.leading, NotchModel.List.rowInset)
            if app.agents.sessions.isEmpty {
                Text("No agents running")
                    .font(Ink.title)
                    .foregroundStyle(Ink.tertiary)
                    .padding(.leading, NotchModel.List.rowInset)
            } else {
                if let session = app.agents.sessions.first, app.prefs.agentLook == .owls {
                    StandByOwls(session: session)
                        .padding(.horizontal, NotchModel.List.rowInset)
                        .padding(.vertical, 6)
                }
                AgentSessionList()
                if let session = detailedSession {
                    SectionDivider()
                    SessionDetails(session: session, showsLink: false)
                }
            }
        }
    }

    /// The session whose agents and steps are listed: the one you picked, else the first, if it
    /// has any. A request takes their room.
    private var detailedSession: AgentSession? {
        guard app.agents.pendingApproval == nil else { return nil }
        if !requiresAuth, let selected = app.agents.selectedSession { return selected }
        return app.agents.sessions.first { !$0.background.isEmpty || $0.plan != nil }
    }

    /// Shows the "how to close" line for a few seconds after the pointer moves.
    private func revealHint() {
        withAnimation(.easeOut(duration: 0.3)) { showsHint = true }
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.6)) { showsHint = false }
        }
    }
}

/// The most important session's manager, large, with its workers beside it and what it's about to
/// do scrolling underneath.
private struct StandByOwls: View {
    let session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 18) {
                CharacterView(.manager(session.state), scale: 4)
                WorkerRow(count: session.background.agents.count, scripts: session.background.shells.count, scale: 2)
            }
            if session.state == .working, let intro = session.plan?.intro {
                MarqueeText(runs: [.init(text: intro, color: Ink.primary)], size: 16, weight: .medium)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Brings one part of StandBy in `step` beats after the black, blurred and a little small or low,
/// and fades it out with the rest. Only cross-fades with Reduce Motion on.
///
/// Parts holding a scroll view rise rather than scale: scaling resizes the scroll view, which
/// leaves it scrolled a few points down.
private struct Entrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presentation: StandByPresentation
    let step: Int
    var scale: CGFloat = 1
    var rise: CGFloat = 0

    func body(content: Content) -> some View {
        let isShown = presentation.phase == .shown
        let isMoving = !isShown && !reduceMotion
        let isEntering = isMoving && presentation.phase == .entering
        content
            .opacity(isShown ? 1 : 0)
            .scaleEffect(isEntering ? scale : 1)
            .offset(y: isEntering ? rise : 0)
            .blur(radius: isMoving ? 14 : 0)
            .animation(animation(isShown: isShown), value: presentation.phase)
    }

    private func animation(isShown: Bool) -> Animation {
        if reduceMotion { return Motion.reduced }
        guard isShown else { return Motion.standbyOut }
        return Motion.standbyIn.delay(presentation.delay + Double(step) * Motion.standbyStagger)
    }
}

private struct AgentsInteractiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether agent rows take clicks (Allow / Deny, jump to terminal). StandBy turns this off
    /// while closing it needs Touch ID, so nobody passing by can approve a command.
    var agentsInteractive: Bool {
        get { self[AgentsInteractiveKey.self] }
        set { self[AgentsInteractiveKey.self] = newValue }
    }
}
