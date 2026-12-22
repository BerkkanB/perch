import SwiftUI

/// What's open under the readings: the agents and steps of the session you clicked, else today's
/// apps when Network is open.
struct OpenDetails: View {
    @Environment(AppModel.self) private var app
    /// Off where there's no Network tile to close the list with again.
    var showsTraffic = true

    var body: some View {
        if let session = app.agents.selectedSession {
            SessionDetails(session: session)
        } else if showsTraffic, app.system.hasReadings, app.traffic.showsApps {
            TrafficAppsList()
        }
    }

    @MainActor
    static func height(app: AppModel, showsTraffic: Bool) -> CGFloat {
        if let session = app.agents.selectedSession { return SessionDetails.height(for: session) }
        guard showsTraffic, app.system.hasReadings, app.traffic.showsApps else { return 0 }
        return TrafficAppsList.height(appCount: app.traffic.today?.apps.count ?? 0)
    }
}

/// ":3000 · 240 MB  2h  ⊗": a script's port and memory, how long it has run, and a button that
/// stops it. The first click asks, since there's no way back.
struct ShellControls: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let shells: [BackgroundWork.Shell]

    @State private var isAsking = false
    @State private var isHovered = false

    var body: some View {
        let pids = shells.compactMap(\.pid)
        let isStopping = pids.contains(where: app.agents.stopping.contains)

        HStack(spacing: 8) {
            if let shell = shells.first, shells.count == 1 {
                if !shell.usage.isEmpty {
                    Text(shell.usage)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(Ink.secondary)
                }
                AgeText(since: shell.startedAt)
            }
            if isInteractive, !pids.isEmpty {
                Button {
                    if isAsking {
                        isAsking = false
                        shells.forEach(app.agents.stop)
                    } else {
                        isAsking = true
                    }
                } label: {
                    Group {
                        if isStopping {
                            Text("Stopping…")
                        } else if isAsking {
                            Text(shells.count == 1 ? "Stop it" : "Stop all")
                        } else {
                            Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isAsking ? Color.white : isHovered ? Ink.primary : Ink.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(isAsking ? Palette.danger : Color.white.opacity(isHovered ? 0.18 : 0.1)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isStopping)
                .onHover { inside in
                    isHovered = inside
                    if !inside { isAsking = false }
                }
                .animation(Motion.hover, value: isHovered)
                .animation(Motion.hover, value: isAsking)
                .help("Stop, with everything it started")
                .accessibilityLabel(isAsking ? "Confirm stopping" : "Stop script")
            }
        }
        .fixedSize()
    }
}

/// Scripts that went on after their agent was gone, in one line with a button that stops them.
struct LeftoversRow: View {
    let shells: [BackgroundWork.Shell]

    var body: some View {
        HStack(spacing: NotchModel.List.cardIndent - AgentCharacter.size.width) {
            AgentMark(.terminal, size: .row)
            MarqueeText(
                shells.count == 1 ? "Left running: \(shells[0].task)" : "\(shells.count) scripts left running: \(shells.map(\.task).joined(separator: ", "))",
                color: Palette.warning, size: 13
            )
            Spacer(minLength: 8)
            ShellControls(shells: shells)
        }
        .padding(.horizontal, NotchModel.List.rowInset)
        .frame(height: NotchModel.List.rowHeight)
        .help("Started by an agent that's gone")
    }
}

/// A session's subagents with what each is doing, its background shells, the steps of its task
/// list, and a link to the app it runs in. One line each, so its height is known beforehand.
struct SessionDetails: View {
    @Environment(AppModel.self) private var app
    let session: AgentSession
    /// The link to its app; StandBy leaves it out.
    var showsLink = true

    static let rowHeight: CGFloat = 28
    static let gap: CGFloat = 6
    static let maxAgents = 5
    static let maxShells = 4
    static let maxSteps = 6
    /// Symbols are centered under the characters.
    private static let symbolWidth = AgentCharacter.size.width

    enum Row: Equatable {
        case agent(BackgroundWork.Subagent)
        case step(AgentPlan.Step)
        case shell(BackgroundWork.Shell)
        case note(symbol: String, text: String)
    }

    static func rows(for session: AgentSession) -> [Row] {
        let agents = session.background.subagents
        var rows = agents.prefix(maxAgents).map(Row.agent)
        if agents.count > maxAgents { rows.append(.note(symbol: "person.2", text: "+\(agents.count - maxAgents) more agents")) }
        let shells = session.background.shells
        rows += shells.prefix(maxShells).map(Row.shell)
        if shells.count > maxShells { rows.append(.note(symbol: "terminal", text: "+\(shells.count - maxShells) more scripts")) }
        // What it does itself first: a command it waits for isn't in the background.
        if session.state == .working, let activity = session.activity {
            rows.insert(.note(symbol: "bolt.fill", text: "Now: \(activity)"), at: 0)
        }
        if session.background.isEmpty { rows.append(.note(symbol: "person.2", text: "Nothing in the background")) }

        // Finished steps make room first.
        var steps = session.plan?.steps ?? []
        while steps.count > maxSteps, steps.first?.state == .completed { steps.removeFirst() }
        return rows + steps.prefix(maxSteps).map(Row.step)
    }

    static func height(for session: AgentSession) -> CGFloat {
        gap + CGFloat(rows(for: session).count + 1) * rowHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.rows(for: session).enumerated()), id: \.offset) { _, row in
                line(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Self.rowHeight)
            }
            if showsLink { link }
        }
        .padding(.top, Self.gap)
        .padding(.horizontal, NotchModel.List.rowInset)
    }

    private var link: some View {
        Button {
            app.agents.jump(to: session.id)
        } label: {
            HStack(spacing: 4) {
                Text("Open in \(session.terminal?.appName ?? "its terminal")")
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12))
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func line(_ row: Row) -> some View {
        switch row {
        case let .agent(agent):
            HStack(spacing: 8) {
                AgentMark(.worker, size: .row)
                text(agent.task, Ink.primary)
                Spacer(minLength: 8)
                text(agent.activity ?? "Starting…", AgentSession.State.background.color)
                AgeText(since: agent.startedAt)
                    .fixedSize()
            }
        case let .step(step):
            HStack(spacing: 8) {
                switch step.state {
                case .completed: symbol("checkmark.circle.fill", Ink.tertiary)
                case .inProgress: DotMatrix(tint: AgentSession.State.working.color, dot: 2.5, gap: 1.25).frame(width: Self.symbolWidth)
                case .pending: symbol("circle.dashed", Ink.tertiary)
                }
                text(step.text, step.state == .inProgress ? Ink.primary : Ink.secondary)
            }
        case let .shell(shell):
            HStack(spacing: 8) {
                AgentMark(.terminal, size: .row)
                text(shell.task, Ink.primary)
                Spacer(minLength: 8)
                ShellControls(shells: [shell])
            }
        case let .note(name, note):
            HStack(spacing: 8) {
                symbol(name, Ink.tertiary)
                text(note, Ink.secondary)
            }
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .frame(width: Self.symbolWidth)
    }

    private func text(_ text: String, _ color: Color) -> some View {
        MarqueeText(text, color: color)
    }
}
