import Foundation

/// Something the closed notch tells you once, for a few seconds: a message such as "Stay Awake ·
/// On", or what just happened in an agent's session.
struct News: Equatable, Identifiable {
    /// What matters more comes first, and is never cut short by what matters less.
    enum Rank: Int, Comparable, CaseIterable {
        /// A session started, went on or paused.
        case update
        case finished
        case needsYou
        /// The answer to something you just did, or a warning.
        case message

        static func < (a: Rank, b: Rank) -> Bool { a.rawValue < b.rawValue }
    }

    /// The session it's about, as it was then.
    struct Subject: Equatable {
        var id: String
        var startedAt: Date
        /// The state it tells of, which the notch shows for as long as it's up.
        var state: AgentSession.State
    }

    let id = UUID()
    var rank: Rank
    var subject: Subject?
    /// Shown in words; without one the session itself is shown.
    var message: HUDMessage?
    var seconds: Double
    /// Has its whole time, whatever comes in meanwhile.
    var isKept = false

    init(message: HUDMessage, seconds: Double, isKept: Bool = false) {
        rank = .message
        self.message = message
        self.seconds = seconds
        self.isKept = isKept
    }

    init(rank: Rank, session: AgentSession, message: HUDMessage? = nil, seconds: Double) {
        self.rank = rank
        subject = Subject(id: session.id, startedAt: session.startedAt, state: rank == .finished ? .done : session.state)
        self.message = message
        self.seconds = seconds
    }

    /// Whether it still holds now that its session is `session`, or gone.
    func isTrue(of session: AgentSession?) -> Bool {
        guard let session else { return rank == .message || message != nil }
        return switch rank {
        case .message: true
        case .finished: session.isTurnComplete
        case .needsYou, .update: session.state == subject?.state
        }
    }
}

/// Decides which news is up. One at a time; the rest wait for their turn, or are dropped once
/// they're old or not true any more. It has no clock of its own: whoever uses it says what time it
/// is, and calls `advance` at `nextChange`.
struct NewsQueue {
    typealias Instant = ContinuousClock.Instant

    /// With others waiting, each still has this long, enough to read it.
    static let atLeast = 3.5
    /// What waited for longer than this isn't news any more, unless it needs you.
    static let staleAfter = 30.0

    private struct Entry {
        var news: News
        var since: Instant
        /// How long it was up before something more important came.
        var shownFor = 0.0
    }

    private var up: (entry: Entry, since: Instant)?
    private var waiting: [Entry] = []

    var current: News? { up?.entry.news }
    var isEmpty: Bool { up == nil && waiting.isEmpty }

    /// Takes in `news`. Whatever else was said about the same session is out of date.
    mutating func add(_ news: News, now: Instant) {
        if let subject = news.subject { remove { $0.subject?.id == subject.id } }
        // Of these only the latest is worth waiting for.
        if news.rank == .update || (news.rank == .message && !news.isKept) {
            waiting.removeAll { $0.news.rank == news.rank && !$0.news.isKept }
        }
        waiting.append(Entry(news: news, since: now))
        advance(now: now)
    }

    /// Drops what isn't true any more of a session that changed.
    mutating func sessionChanged(_ id: String, to session: AgentSession?, now: Instant) {
        remove { $0.subject?.id == id && !$0.isTrue(of: session) }
        advance(now: now)
    }

    mutating func clear() {
        up = nil
        waiting = []
    }

    /// Moves on to what should be up at `now`.
    mutating func advance(now: Instant) {
        if let end, end <= now { up = nil }
        waiting.removeAll { $0.news.rank < .needsYou && Self.seconds(from: $0.since, to: now) > Self.staleAfter }
        guard let next = next else { return }
        if let (entry, since) = up {
            guard Self.replaces(waiting[next].news, entry.news) else { return }
            var entry = entry
            entry.shownFor += Self.seconds(from: since, to: now)
            // What was cut short by something else comes back for the rest of its time.
            let comesBack = waiting[next].news.rank != entry.news.rank && entry.news.seconds - entry.shownFor >= 1
            up = (waiting.remove(at: next), now)
            if comesBack { waiting.insert(entry, at: 0) }
        } else {
            up = (waiting.remove(at: next), now)
        }
    }

    /// When to call `advance` again.
    var nextChange: Instant? { end }

    /// When the current one makes room: after its time, or sooner with others waiting. A mere
    /// update doesn't hurry anything.
    private var end: Instant? {
        guard let (entry, since) = up else { return nil }
        let isHurried = !entry.news.isKept && waiting.contains { $0.news.rank > .update }
        let whole = isHurried ? min(entry.news.seconds, Self.atLeast) : entry.news.seconds
        return since.advanced(by: .seconds(max(0, whole - entry.shownFor)))
    }

    /// The most important one waiting, the first to come if there are several.
    private var next: Int? {
        waiting.indices.min { a, b in
            waiting[a].news.rank != waiting[b].news.rank ? waiting[a].news.rank > waiting[b].news.rank : a < b
        }
    }

    /// Whether `new` doesn't wait for `old` to have its time. Asks and finishes wait for each other.
    private static func replaces(_ new: News, _ old: News) -> Bool {
        if old.isKept { return new.isKept }
        guard new.rank == old.rank else { return new.rank > old.rank }
        return new.rank == .message || new.rank == .update
    }

    private mutating func remove(where isOut: (News) -> Bool) {
        waiting.removeAll { isOut($0.news) }
        if let current, isOut(current) { up = nil }
    }

    private static func seconds(from start: Instant, to end: Instant) -> Double {
        let duration = start.duration(to: end)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
