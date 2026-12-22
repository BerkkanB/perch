import SwiftUI
import Observation

/// A short message that slides out of the notch, e.g. "Stay Awake · On".
struct HUDMessage: Equatable, Identifiable {
    let id = UUID()
    var symbol: String
    var title: String
    var value: String
    var tint: Color
    /// A quieter word after the value, e.g. how long a turn took.
    var detail: String?
    /// An agent finished: shown with the animated tick, in wings sized to the name.
    var isDone = false

    /// "✓ auth-service ··· Done 4m" when an agent finishes. It stays up longer than a switch's
    /// HUD, since it arrives while you're looking at something else.
    static func done(_ title: String, after elapsed: TimeInterval? = nil) -> HUDMessage {
        HUDMessage(
            symbol: "checkmark.circle.fill", title: title, value: "Done", tint: Palette.good,
            detail: elapsed.map(DurationFormat.tight), isDone: true
        )
    }

    static let doneSeconds = 3.5
}

extension HUDMessage {
    /// For the turn `session` just finished.
    static func done(_ session: AgentSession) -> HUDMessage {
        .done(session.title ?? session.project, after: session.turnStartedAt.map { session.updatedAt.timeIntervalSince($0) })
    }
}

/// Everything the closed notch says for a moment goes through here, one at a time. `NewsQueue`
/// has the rules; this gives it the time.
@MainActor
@Observable
final class HUDCenter {
    /// What's up now.
    private(set) var news: News?

    var current: HUDMessage? { news?.message }

    @ObservationIgnored private var queue = NewsQueue()
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Whether there's a place to show it; what can't be seen mustn't keep the rest waiting.
    @ObservationIgnored var canShow: (News) -> Bool = { _ in true }

    /// Shows `message`, replacing any other message. 1.5 s is long enough to read a short HUD
    /// (Boring Notch uses the same); each new message restarts the clock.
    ///
    /// Pass `keep` for one that comes only once, at a moment when others are likely too: they
    /// wait until it has had its time.
    func show(_ message: HUDMessage, for seconds: Double = 1.5, keep: Bool = false) {
        tell(News(message: message, seconds: seconds, isKept: keep))
    }

    /// Shows `news` when it's its turn.
    func tell(_ news: News) {
        guard canShow(news) else { return }
        queue.add(news, now: .now)
        update()
    }

    /// Takes back what isn't true any more of a session.
    func sessionChanged(_ id: String, to session: AgentSession?) {
        guard !queue.isEmpty else { return }
        queue.sessionChanged(id, to: session, now: .now)
        update()
    }

    func dismiss() {
        queue.clear()
        update()
    }

    private func update() {
        if news != queue.current { news = queue.current }
        timer?.cancel()
        timer = queue.nextChange.map { change in
            Task { [weak self] in
                try? await Task.sleep(until: change, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                queue.advance(now: .now)
                update()
            }
        }
    }
}
