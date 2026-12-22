import Foundation

/// When agents show beside the camera.
enum AgentDisplay: String, CaseIterable, Identifiable {
    /// For as long as one works or waits.
    case always
    /// When one starts, asks or finishes, then back behind the notch.
    case events
    case never

    var id: Self { self }

    var title: String {
        switch self {
        case .always: "Always"
        case .events: "When something happens"
        case .never: "Never"
        }
    }
}

/// What stands for an agent beside the camera.
enum AgentParts: String, CaseIterable, Identifiable {
    case both, character, text

    var id: Self { self }

    var title: String {
        switch self {
        case .both: "Character and text"
        case .character: "Only the character"
        case .text: "Only text"
        }
    }

    var showsCharacter: Bool { self != .text }
    var showsText: Bool { self != .character }
}

/// How the list orders sessions. A request with buttons comes first in every order: only the
/// first session is written out with room for them.
enum SessionOrder: String, CaseIterable, Identifiable {
    case needsYou, recent, started, name

    var id: Self { self }

    var title: String {
        switch self {
        case .needsYou: "Needs you first"
        case .recent: "Latest activity"
        case .started: "Newest session"
        case .name: "Name"
        }
    }

    var detail: String {
        switch self {
        case .needsYou: "Sessions waiting for you, then the latest activity."
        case .recent: "Whatever happened last comes first, waiting or not."
        case .started: "The session you started last comes first, so rows stay put while agents work."
        case .name: "Alphabetical, so every session keeps its place."
        }
    }

    /// Whether `a` goes above `b`.
    func puts(_ a: AgentSession, above b: AgentSession) -> Bool {
        let requests = (a.approval != nil, b.approval != nil)
        if requests.0 != requests.1 { return requests.0 }
        switch self {
        case .needsYou:
            let asks = (a.state == .waiting, b.state == .waiting)
            if asks.0 != asks.1 { return asks.0 }
        case .recent:
            break
        case .started:
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
        case .name:
            let order = (a.title ?? a.project).localizedStandardCompare(b.title ?? b.project)
            if order != .orderedSame { return order == .orderedAscending }
            return a.id < b.id
        }
        return a.orderedAt != b.orderedAt ? a.orderedAt > b.orderedAt : a.id < b.id
    }
}

/// How far the notch reaches on each side of the camera when it has text to show.
enum NotchWidth {
    static let standard: Double = 230
    static let range: ClosedRange<Double> = 150...330
}
