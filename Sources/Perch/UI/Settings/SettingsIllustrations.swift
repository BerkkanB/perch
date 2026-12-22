import SwiftUI

// Drawings of what the options do. They follow the settings as you change them, and use made-up
// sessions, so they look the same whatever your agents are up to.

/// The desktop behind the drawings: a plain gray, so the notch is what you see.
struct SampleDesktop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            colors: colorScheme == .dark ? [Color(white: 0.36), Color(white: 0.27)] : [Color(white: 0.84), Color(white: 0.74)],
            startPoint: .top, endPoint: .bottom
        )
    }
}

private struct NotchOutline: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).path(in: rect)
    }
}

/// One of the owls, or the dots that take its place.
private struct SampleCharacter: View {
    @Environment(AppModel.self) private var app: AppModel?
    let character: AgentCharacter
    let showsOwls: Bool
    var scale: CGFloat = 1

    var body: some View {
        if showsOwls { OwlView(character, scale: scale, pack: app?.characterPack) } else { AgentDots(character: character, size: .row) }
    }
}

/// The top of a screen with the notch at the chosen width.
struct NotchPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// With full text on, as wide as it's set; nil for the short notch.
    let fullWing: Double?
    let display: AgentDisplay
    let parts: AgentParts
    let showsOwls: Bool

    private var wing: Double { fullWing ?? (parts.showsText ? NotchModel.shortAgentWing : NotchModel.characterWing) }

    /// With "When something happens", the wings come and go.
    @State private var isOut = true

    /// The drawing's size against the screen's.
    private static let scale = 0.8
    private static let camera: CGFloat = 92

    private var showsWings: Bool {
        switch display {
        case .always: true
        case .events: isOut
        case .never: false
        }
    }

    var body: some View {
        // The widest doesn't fit the drawing at that size; half as much shows it as well.
        let side = showsWings ? (fullWing == nil ? wing * Self.scale : wing * 0.55) : 0

        ZStack(alignment: .top) {
            SampleDesktop()
            Rectangle().fill(.black.opacity(0.08)).frame(height: 27)
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    if parts.showsCharacter { SampleCharacter(character: .manager(.working), showsOwls: showsOwls) }
                    if parts.showsText {
                        Text(fullWing == nil ? "web-app" : "Fix the login bug")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .fixedSize()
                    }
                }
                .padding(.leading, 9)
                .frame(width: side, alignment: .leading)
                .clipped()
                Color.clear.frame(width: Self.camera)
                Text(fullWing == nil ? "login.swift" : "Run every test, then check the build")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize()
                    .padding(.leading, 6)
                    .frame(width: max(0, side - 9), alignment: fullWing == nil ? .trailing : .leading)
                    .clipped()
                    .padding(.trailing, showsWings ? 9 : 0)
                    .opacity(parts.showsText ? 1 : 0)
            }
            .opacity(showsWings ? 1 : 0)
            .frame(width: Self.camera + 2 * side, height: 28)
            .background(.black, in: NotchOutline(radius: 9))
        }
        .frame(height: 76)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15), value: showsWings)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15), value: fullWing == nil)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15), value: parts)
        .accessibilityHidden(true)
        .task(id: display) {
            isOut = true
            guard display == .events, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                isOut.toggle()
            }
        }
    }
}

/// A row of drawings to pick from, the picked one ringed.
struct ChoiceRow<Choice: Hashable, Thumbnail: View>: View {
    let choices: [Choice]
    @Binding var selection: Choice
    let title: (Choice) -> String
    /// Fewer share one row.
    var perRow = 3
    @ViewBuilder let thumbnail: (Choice) -> Thumbnail

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: min(perRow, max(1, choices.count))), spacing: 14
        ) {
            ForEach(choices, id: \.self) { choice in
                let isSelected = choice == selection
                Button { selection = choice } label: {
                    VStack(spacing: 8) {
                        thumbnail(choice)
                            .frame(maxWidth: .infinity)
                            .frame(height: 66)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .padding(3)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(isSelected ? Palette.stayAwake : .clear, lineWidth: 2.5)
                            }
                        Text(title(choice))
                            .font(.callout)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .multilineTextAlignment(.center)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(choice))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }
}

struct AgentDisplayThumbnail: View {
    let display: AgentDisplay

    var body: some View {
        ZStack(alignment: .top) {
            SampleDesktop()
            if display == .events {
                // Where it comes out to, and goes back from.
                NotchOutline(radius: 6)
                    .fill(.black.opacity(0.12))
                    .overlay { NotchOutline(radius: 6).stroke(.primary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])) }
                    .frame(width: 112, height: 17)
                    .offset(y: -1)
            }
            HStack {
                if display == .always {
                    Circle().fill(.blue).frame(width: 6, height: 6)
                    Spacer()
                    Capsule().fill(.white.opacity(0.6)).frame(width: 22, height: 3)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: display == .always ? 112 : 42, height: 16)
            .background(.black, in: NotchOutline(radius: 6))
        }
    }
}

/// The notch's left half up close, with the character, a name, or both.
struct AgentPartsThumbnail: View {
    let parts: AgentParts
    let showsOwls: Bool

    var body: some View {
        ZStack(alignment: .top) {
            SampleDesktop()
            HStack(spacing: 6) {
                if parts.showsCharacter { SampleCharacter(character: .manager(.working), showsOwls: showsOwls, scale: 1.2) }
                if parts.showsText {
                    Text("web-app")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(.black, in: NotchOutline(radius: 10))
        }
    }
}

/// "owls", "dots" or one of your own, in three states.
struct CharacterThumbnail: View {
    @Environment(AppModel.self) private var app
    let name: String

    var body: some View {
        HStack(spacing: name == "dots" ? 22 : 4) {
            ForEach([AgentSession.State.working, .waiting, .done], id: \.self) { state in
                if name == "dots" {
                    AgentDots(character: .manager(state), size: state == .working ? .card : .row)
                } else {
                    OwlView(.manager(state), scale: 1.6, pack: app.characters.packs[name])
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

/// Four sessions that take the places the chosen order gives them, sorted by the same rule as
/// the real list.
struct SessionOrderPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let order: SessionOrder

    private static let samples: [AgentSession] = {
        func sample(_ name: String, _ turn: AgentSession.Turn, asks: Bool = false, started: TimeInterval, active: TimeInterval) -> AgentSession {
            var session = AgentSession(
                id: name, agent: .claude, cwd: "", turn: turn, startedAt: .now.addingTimeInterval(-started * 60)
            )
            if asks { session.requests = [.init(approval: nil, place: .app)] }
            session.title = name
            session.orderedAt = .now.addingTimeInterval(-active * 60)
            return session
        }
        return [
            sample("Update the docs", .finished, started: 20, active: 1),
            sample("Add dark mode", .running, started: 5, active: 3),
            sample("Fix the login bug", .running, asks: true, started: 60, active: 6),
            sample("Clean up tests", .none, started: 90, active: 40),
        ]
    }()

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.samples.sorted { order.puts($0, above: $1) }) { session in
                HStack(spacing: 9) {
                    Circle().fill(session.state.color).frame(width: 7, height: 7)
                    Text(session.title ?? "").foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Text(Self.word(for: session.state)).foregroundStyle(session.state.color)
                }
                .font(.system(size: 12))
                .frame(height: 25)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.black, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1), value: order)
        .accessibilityHidden(true)
    }

    private static func word(for state: AgentSession.State) -> String {
        switch state {
        case .waiting: "needs you"
        case .working: "working"
        case .done: "done"
        case .idle, .background: "idle"
        }
    }
}

/// What keeps the Mac awake with the settings as they are: four made-up things that could go on,
/// a sun beside those that count, and when it turns off by itself.
struct StayAwakePreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Turned on with its switch, so nothing else matters until it's off.
    let isOnByHand: Bool
    let followsAgents: Bool
    let countsScripts: Bool
    let countsServers: Bool
    let countsWaiting: Bool
    let graceMinutes: Int
    /// The battery level it turns off at; nil when it doesn't.
    let lowBattery: Int?
    let offWhenHot: Bool
    let offOnQuit: Bool

    enum Sample: CaseIterable {
        case agent, waiting, script, server

        var name: String {
            switch self {
            case .agent: "Fix the login bug"
            case .waiting: "Add dark mode"
            case .script: "Export the video"
            case .server: "Dev server"
            }
        }

        var kind: String {
            switch self {
            case .agent: "working"
            case .waiting: "needs you"
            case .script: "script"
            case .server: "server"
            }
        }

        var color: Color {
            switch self {
            case .agent: AgentSession.State.working.color
            case .waiting: AgentSession.State.waiting.color
            case .script, .server: AgentSession.State.background.color
            }
        }
    }

    func counts(_ sample: Sample) -> Bool {
        guard followsAgents, !isOnByHand else { return false }
        return switch sample {
        case .agent: true
        case .waiting: countsWaiting
        case .script: countsScripts
        case .server: countsServers
        }
    }

    var title: String {
        if isOnByHand { return "Awake until you turn it off" }
        guard followsAgents else { return "Sleeps as usual" }
        return "Awake for these, and \(graceMinutes) min after"
    }

    private var limits: [(symbol: String, text: String)] {
        [
            lowBattery.map { ("battery.25percent", "at \($0)%") },
            offWhenHot ? ("thermometer.high", "when hot") : nil,
            offOnQuit ? ("power", "when Perch quits") : nil,
        ].compactMap { $0 }
    }

    private var isAwake: Bool { isOnByHand || followsAgents }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: isAwake ? "sun.max.fill" : "moon.zzz.fill")
                    .foregroundStyle(isAwake ? Palette.stayAwake : Ink.tertiary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18)
                Text(title)
                    .foregroundStyle(.white)
                    .contentTransition(.opacity)
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(height: 30)

            ForEach(Sample.allCases, id: \.self) { sample in
                let counts = counts(sample)
                HStack(spacing: 9) {
                    Circle().fill(sample.color).frame(width: 7, height: 7).frame(width: 18)
                    Text(sample.name).foregroundStyle(.white.opacity(0.9))
                    Text(sample.kind).foregroundStyle(sample.color)
                    Spacer()
                    Image(systemName: counts ? "sun.max.fill" : "moon.zzz")
                        .foregroundStyle(counts ? Palette.stayAwake : Ink.tertiary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .font(.system(size: 12))
                .frame(height: 24)
                .opacity(counts ? 1 : 0.45)
            }

            HStack(spacing: 14) {
                Text(limits.isEmpty ? "Nothing turns it off by itself" : "Turns off")
                ForEach(limits, id: \.symbol) { limit in
                    Label(limit.text, systemImage: limit.symbol)
                        .labelStyle(.titleAndIcon)
                        .transition(.opacity)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Ink.secondary)
            .padding(.leading, 27)
            .frame(height: 28)
            .opacity(isAwake ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: title)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: Sample.allCases.map(counts))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: limits.map(\.text))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// StandBy in small: the clock, and the agents beside it.
struct StandByPreview: View {
    let showsOwls: Bool

    var body: some View {
        HStack(spacing: 0) {
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 40, weight: .thin, design: .rounded))
                    .foregroundStyle(.white)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 7) {
                if showsOwls { SampleCharacter(character: .manager(.working), showsOwls: true, scale: 1.5) }
                ForEach([(Color.blue, 86.0), (.green, 64), (.gray, 74)], id: \.1) { color, width in
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 5, height: 5)
                        Capsule().fill(.white.opacity(0.35)).frame(width: width, height: 4)
                    }
                }
            }
        }
        .padding(.horizontal, 44)
        .frame(height: 124)
        .frame(maxWidth: .infinity)
        .background(.black, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }
}
