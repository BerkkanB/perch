import Foundation

/// What the closed notch says about agents, all of it decided here at once: the session beside the
/// camera, the message, "+N" and the light. The views only draw it, so they can't contradict each
/// other.
struct NotchScene: Equatable {
    /// What it's decided from.
    struct Input {
        var sessions: [AgentSession]
        var news: News?
        /// Counts the turns the busy sessions take beside the camera.
        var rotation = 0
        var display = AgentDisplay.always
        var showsMessages = true
        /// Sample agents take the place of yours: nothing happens in them.
        var isShowcase = false
    }

    /// The session beside the camera.
    struct Shown: Equatable {
        var session: AgentSession
        /// Done while the news says so, even if a server it started runs on.
        var state: AgentSession.State
    }

    /// In words, in place of what's beside the camera.
    var message: HUDMessage?
    var shown: Shown?
    /// Other agents working or waiting, shown as "+N".
    var others = 0
    /// One of those needs you.
    var othersNeedYou = false
    /// A part for the session shown and each other busy one, in the order they started, which stays
    /// the same whichever of them did something last.
    var light: [NotchLightPart] = []

    static let maxLightParts = 6

    init(_ input: Input) {
        let active = AgentCenter.active(input.sessions)
        let news = input.news.flatMap { news in
            news.message == nil ? (input.display == .never ? nil : news) : (input.showsMessages ? news : nil)
        }
        message = news?.message

        if let news {
            // A message that isn't about a session leaves the camera to itself.
            shown = news.subject.flatMap { subject in
                input.sessions.first { $0.id == subject.id }.map { Shown(session: $0, state: subject.state) }
            }
        } else if input.display == .always, !active.isEmpty {
            // The one that asked last, else each in turn.
            let waiting = active.filter { $0.state == .waiting }.max { $0.orderedAt < $1.orderedAt }
            shown = (waiting ?? active[input.rotation % active.count]).asShown
        }

        // The session it's about may have closed since.
        let subject = news?.subject ?? shown.map { News.Subject(id: $0.session.id, startedAt: $0.session.startedAt, state: $0.state) }
        let rest = active.filter { $0.id != subject?.id }
        others = rest.count
        othersNeedYou = rest.contains { $0.state == .waiting }

        var parts = rest.map { News.Subject(id: $0.id, startedAt: $0.startedAt, state: $0.state) }
        // Too many to tell apart: the ones that need you keep their parts.
        parts = parts.filter { $0.state == .waiting } + parts.filter { $0.state != .waiting }
        if let subject, subject.state != .idle { parts.insert(subject, at: 0) }
        light = parts.prefix(Self.maxLightParts)
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
            .map { NotchLightPart(id: $0.id, state: $0.state) }
    }

    /// The sample agents, each in its turn, as `display` has them show.
    static func showcase(turn: Int, display: AgentDisplay) -> NotchScene {
        let samples = AgentSession.samples
        // With "When something happens" they go back behind the notch every other turn.
        let isHidden = display == .never || (display == .events && turn % 2 == 1)
        let sample = samples[(display == .events ? turn / 2 : turn) % samples.count]
        return NotchScene(Input(
            sessions: samples,
            news: isHidden ? nil : News(rank: sample.state == .waiting ? .needsYou : .update, session: sample, seconds: 0),
            display: isHidden ? .never : display
        ))
    }
}

private extension AgentSession {
    var asShown: NotchScene.Shown { .init(session: self, state: state) }
}
