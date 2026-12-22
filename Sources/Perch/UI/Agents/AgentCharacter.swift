import AppKit
import SwiftUI

/// Perch's little pixel owls: a manager in glasses and a tie for each session, a worker at a
/// laptop for each of its subagents; and a small terminal on legs for background shells. Their
/// drawings and moves are in OwlDrawings.swift.
enum AgentCharacter: Hashable {
    case manager(AgentSession.State)
    case worker
    case terminal

    static let all: [AgentCharacter] = [.working, .waiting, .done, .idle, .background].map { .manager($0) } + [.worker, .terminal]

    /// One picture and how long it stays.
    struct Frame {
        var parts: [Part]
        var duration: TimeInterval
    }

    /// A drawing placed on the grid, later ones over earlier ones. Its letters are colors (see
    /// `color`), "." is clear.
    struct Part {
        var rows: [String]
        var x: Int
        var y: Int

        func moved(_ dx: Int, _ dy: Int) -> Part { Part(rows: rows, x: x + dx, y: y + dy) }
    }

    static let columns = 16
    static let rows = 14
    /// Three device pixels per pixel on a Retina display, so every edge stays sharp.
    static let pixel: CGFloat = 1.5
    static let size = CGSize(width: CGFloat(columns) * pixel, height: CGFloat(rows) * pixel)

    /// The plumage, in the state's color, so it still reads at a glance.
    var tint: NSColor {
        switch self {
        case .manager(.idle): NSColor(white: 0.5, alpha: 1)
        case let .manager(state): NSColor(state.color)
        case .worker: .systemTeal
        case .terminal: NSColor(white: 0.62, alpha: 1)
        }
    }

    func color(_ letter: Character) -> NSColor? {
        switch letter {
        case "B": tint
        case "D": tint.blended(withFraction: 0.35, of: .black)
        case "P": tint.blended(withFraction: 0.45, of: .white)
        case "K": .black
        case "W": .white
        case "R": .systemRed
        case "Y": .systemYellow
        case "G": .systemGreen
        case "M": .systemBrown
        case "L": NSColor(white: 0.78, alpha: 1)
        case "S": NSColor(white: 0.45, alpha: 1)
        default: nil
        }
    }

    /// Plays through once and stays on its last frame: asleep is asleep, with nothing to watch.
    var playsOnce: Bool { self == .manager(.idle) }

    /// `frame` as letters, its parts laid over each other.
    func grid(of frame: Frame) -> [String] {
        var grid = Array(repeating: Array(repeating: Character("."), count: Self.columns), count: Self.rows)
        for part in frame.parts {
            for (row, line) in part.rows.enumerated() {
                for (column, letter) in line.enumerated() where letter != "." {
                    let (x, y) = (part.x + column, part.y + row)
                    if (0..<Self.columns).contains(x), (0..<Self.rows).contains(y) { grid[y][x] = letter }
                }
            }
        }
        return grid.map { String($0) }
    }

    /// Draws `frame` at one pixel per pixel; the layer scales it up. A character of your own
    /// (`pack`) brings colors for its letters.
    func image(of frame: Frame, pack: CharacterPack? = nil) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Self.columns, height: Self.rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            for part in frame.parts {
                for (row, line) in part.rows.enumerated() {
                    for (column, letter) in line.enumerated() {
                        guard let color = pack?.color(letter) ?? color(letter) else { continue }
                        context.setFillColor(color.cgColor)
                        context.fill(CGRect(x: part.x + column, y: Self.rows - 1 - part.y - row, width: 1, height: 1))
                    }
                }
            }
        }
        return context.makeImage()
    }
}

/// The owl, or the character of your own that takes its place. `AgentMark` shows this or the dots.
struct CharacterView: View {
    @Environment(AppModel.self) private var app: AppModel?
    let character: AgentCharacter
    let scale: CGFloat

    /// `scale` 1 is the size beside text; whole steps keep the pixels sharp.
    init(_ character: AgentCharacter, scale: CGFloat = 1) {
        self.character = character
        self.scale = scale
    }

    var body: some View {
        OwlView(character, scale: scale, pack: app?.characterPack)
    }
}

/// An animated character. Its frames are drawn once and flipped through by Core Animation in the
/// window server, so it costs the app nothing while it moves. With Reduce Motion on it stands still.
struct OwlView: NSViewRepresentable {
    let character: AgentCharacter
    let scale: CGFloat
    /// Drawn from this instead of the owl.
    let pack: CharacterPack?

    init(_ character: AgentCharacter, scale: CGFloat = 1, pack: CharacterPack? = nil) {
        self.character = character
        self.scale = scale
        self.pack = pack
    }

    func makeNSView(context: Context) -> CharacterNSView { CharacterNSView() }
    func updateNSView(_ view: CharacterNSView, context: Context) { view.show(character, pack: pack) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CharacterNSView, context: Context) -> CGSize? {
        CGSize(width: AgentCharacter.size.width * scale, height: AgentCharacter.size.height * scale)
    }
}

final class CharacterNSView: NSView {
    private struct Film {
        var images: [CGImage]
        /// When each frame starts, from 0 to 1, with the end.
        var times: [NSNumber]
        var duration: TimeInterval
    }

    private struct Role: Hashable {
        var character: AgentCharacter
        var pack: CharacterPack?
        var playsOnce: Bool { character.playsOnce }
    }

    private static var films: [Role: Film] = [:]
    private var shown: Role?
    private let picture = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.magnificationFilter = .nearest
        picture.contentsGravity = .resize
        layer?.addSublayer(picture)
        layer?.masksToBounds = false
        setAccessibilityElement(false)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The room over their heads is mostly empty: two points up, they stand level with text.
        picture.frame = bounds.offsetBy(dx: 0, dy: 2)
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Clicks belong to the row it's in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ character: AgentCharacter, pack: CharacterPack? = nil) {
        let role = Role(character: character, pack: pack)
        guard role != shown else { return }
        shown = role
        play()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        play()
    }

    private func play() {
        guard let shown, window != nil else { return }
        let film = Self.film(of: shown)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = shown.playsOnce ? film.images.last : film.images.first
        CATransaction.commit()
        picture.removeAnimation(forKey: "film")
        guard !Motion.reduceMotion else { return }

        let flip = CAKeyframeAnimation(keyPath: "contents")
        flip.values = film.images
        flip.keyTimes = film.times
        flip.calculationMode = .discrete
        flip.duration = film.duration
        if !shown.playsOnce {
            flip.repeatCount = .infinity
            flip.isRemovedOnCompletion = false
            // Each at its own moment, so a row of them doesn't move in step.
            flip.timeOffset = .random(in: 0..<film.duration)
        }
        picture.add(flip, forKey: "film")
    }

    private static func film(of role: Role) -> Film {
        if let film = films[role] { return film }
        // Each version of a character being worked on is a new one; don't keep them all.
        if films.count > 80 { films = films.filter { $0.key.pack == nil } }
        let ownFrames = role.pack?.frames(for: role.character)
        let pack = ownFrames == nil ? nil : role.pack
        let frames = ownFrames ?? role.character.frames
        let duration = frames.reduce(0) { $0 + $1.duration }
        var times: [NSNumber] = [0]
        var elapsed: TimeInterval = 0
        for frame in frames {
            elapsed += frame.duration
            times.append(NSNumber(value: min(1, elapsed / duration)))
        }
        let film = Film(images: frames.compactMap { role.character.image(of: $0, pack: pack) }, times: times, duration: duration)
        films[role] = film
        return film
    }
}
