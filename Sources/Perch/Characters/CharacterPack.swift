import AppKit

/// A character of your own: a JSON file of small pixel drawings, one list of frames per state.
/// Text rather than an image or a Lottie file, so Claude can draw it and change one ear at a
/// time; and only data, so one from someone else can't do anything but look odd.
struct CharacterPack: Hashable, Sendable {
    enum State: String, CaseIterable, Sendable {
        case working, waiting, done, idle, background, worker, terminal
    }

    struct Frame: Hashable, Sendable {
        var rows: [String]
        var milliseconds: Int
    }

    /// What's wrong with a file, all of it at once, worded so whoever wrote the file can fix it.
    struct Problems: LocalizedError, Equatable {
        var list: [String]
        var errorDescription: String? { list.joined(separator: "\n") }
    }

    static let maxBytes = 64 * 1024
    static let maxFrames = 24
    static let milliseconds = 60...5000

    var name: String
    /// Colors by letter, as RRGGBB. They win over the built-in letters.
    var colors: [Character: UInt32]
    var states: [State: [Frame]]

    // MARK: Reading

    init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw Problems(list: ["The file is over \(Self.maxBytes / 1024) KB."]) }
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? "check commas and quotes"
            throw Problems(list: ["Not valid JSON: \(detail)"])
        }
        guard let root = json as? [String: Any] else { throw Problems(list: ["The file must be one JSON object."]) }
        var problems: [String] = []

        name = (root["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 24 { problems.append("\"name\" must be 1 to 24 characters.") }

        colors = [:]
        for (key, value) in (root["colors"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard key.count == 1, let letter = key.first, letter != "." else {
                problems.append("colors: \"\(key)\" must be a single character, and not \".\".")
                continue
            }
            let hex = (value as? String ?? "").drop { $0 == "#" }
            guard hex.count == 6, let color = UInt32(hex, radix: 16) else {
                problems.append("colors.\(key): use \"#RRGGBB\".")
                continue
            }
            colors[letter] = color
        }

        states = [:]
        let drawn = root["states"] as? [String: Any] ?? [:]
        for key in drawn.keys.sorted() where State(rawValue: key) == nil {
            problems.append("states.\(key) isn't a state. Use: \(State.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        for state in State.allCases {
            guard let value = drawn[state.rawValue] else { continue }
            guard let list = value as? [[String: Any]], !list.isEmpty else {
                problems.append("states.\(state.rawValue) must be a list with at least one frame.")
                continue
            }
            if list.count > Self.maxFrames { problems.append("states.\(state.rawValue): at most \(Self.maxFrames) frames, it has \(list.count).") }
            states[state] = list.prefix(Self.maxFrames).enumerated().map { index, frame in
                let place = "states.\(state.rawValue)[\(index)]"
                let rows = frame["rows"] as? [String] ?? []
                if rows.isEmpty { problems.append("\(place): \"rows\" is missing.") }
                if rows.count > AgentCharacter.rows { problems.append("\(place): \(rows.count) rows, at most \(AgentCharacter.rows).") }
                for (number, row) in rows.enumerated() where row.count > AgentCharacter.columns {
                    problems.append("\(place) row \(number): \(row.count) wide, at most \(AgentCharacter.columns).")
                }
                if Set(rows.map(\.count)).count > 1 {
                    problems.append("\(place): rows differ in length (\(rows.map { String($0.count) }.joined(separator: ","))). Pad them with \".\".")
                }
                let unknown = Set(rows.joined()).filter { $0 != "." && colors[$0] == nil && !Self.builtInLetters.contains($0) }
                if !unknown.isEmpty { problems.append("\(place): no color for \(unknown.sorted().map { "\"\($0)\"" }.joined(separator: ", ")).") }
                let milliseconds = (frame["ms"] as? NSNumber)?.intValue ?? 0
                if !Self.milliseconds.contains(milliseconds) {
                    problems.append("\(place): \"ms\" must be \(Self.milliseconds.lowerBound) to \(Self.milliseconds.upperBound).")
                }
                return Frame(rows: rows, milliseconds: milliseconds)
            }
        }
        if states[.working] == nil { problems.append("states.working is required.") }
        guard problems.isEmpty else { throw Problems(list: problems) }
    }

    /// Letters with a color of their own. B, D and P are the state's color, a darker and a paler
    /// one, so a character that wears them changes with its state by itself.
    static let builtInLetters: Set<Character> = ["B", "D", "P", "K", "W", "R", "Y", "G", "M", "L", "S"]

    /// What works but could be better.
    var hints: [String] {
        var hints: [String] = []
        for state in [State.waiting, .done] {
            let frames = states[state]
            let wearsStateColor = (frames ?? states[.working] ?? []).contains { frame in
                frame.rows.contains { row in row.contains { "BDP".contains($0) && colors[$0] == nil } }
            }
            if frames == nil {
                hints.append("No \"\(state.rawValue)\" drawing: it uses \"working\"" + (wearsStateColor ? "." : ", so the two look the same. Draw one, or wear B, D or P somewhere."))
            }
        }
        if states[.working]?.count == 1 { hints.append("\"working\" has one frame, so it stands still.") }
        hints += [(State.working, AgentSession.State.working), (.waiting, .waiting), (.done, .done), (.idle, .idle), (.background, .background)]
            .compactMap(clash)
        return hints
    }

    /// The state's color next to one of the character's own that's nearly the same: whatever
    /// wears B disappears, just where it should stand out.
    private func clash(_ state: State, _ session: AgentSession.State) -> String? {
        let letters = Set((states[state] ?? states[.working] ?? []).flatMap(\.rows).joined())
        guard letters.contains("B"), colors["B"] == nil, let tint = Self.rgb(AgentCharacter.manager(session).tint) else { return nil }
        let close = colors.keys.sorted().filter { letter in
            guard letters.contains(letter), let own = color(letter).flatMap(Self.rgb) else { return false }
            return hypot(hypot(own.0 - tint.0, own.1 - tint.1), own.2 - tint.2) < 0.28
        }
        guard !close.isEmpty else { return nil }
        let names = close.map { "\"\($0)\"" }.joined(separator: " and ")
        return "In \"\(state.rawValue)\" B is \(Self.hex(of: session)), nearly the same as your \(names), so it can't be told apart there. "
            + "Put P or white around it in that state, or show the state another way, such as a yellow \"!\"."
    }

    private static func rgb(_ color: NSColor) -> (Double, Double, Double)? {
        var result: (Double, Double, Double)?
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB).map { (Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)) }
        }
        return result
    }

    /// What B is while a session is in `state`.
    static func hex(of state: AgentSession.State) -> String { hex(of: .manager(state)) }

    static func hex(of character: AgentCharacter) -> String {
        guard let (red, green, blue) = rgb(character.tint) else { return "?" }
        return String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    // MARK: Drawing

    /// The frames for `character`; nil where Perch's own drawing fits better.
    func frames(for character: AgentCharacter) -> [AgentCharacter.Frame]? {
        let state: State = switch character {
        case .manager(.working): .working
        case .manager(.waiting): .waiting
        case .manager(.done): .done
        case .manager(.idle): .idle
        case .manager(.background): .background
        case .worker: .worker
        case .terminal: .terminal
        }
        if let frames = states[state] { return Self.placed(frames) }
        switch state {
        case .terminal: return nil
        // At rest is at rest.
        case .idle: return Self.placed(Array((states[.working] ?? []).prefix(1)))
        default: return Self.placed(states[.working] ?? [])
        }
    }

    /// Each drawing stands on the ground in the middle of the grid. All of a state's frames are
    /// placed by its largest, so nothing shifts from one to the next.
    private static func placed(_ frames: [Frame]) -> [AgentCharacter.Frame] {
        let width = frames.compactMap { $0.rows.first?.count }.max() ?? 0
        let x = (AgentCharacter.columns - width) / 2
        return frames.map { frame in
            AgentCharacter.Frame(
                parts: [.init(rows: frame.rows, x: x, y: AgentCharacter.rows - frame.rows.count)],
                duration: Double(frame.milliseconds) / 1000
            )
        }
    }

    func color(_ letter: Character) -> NSColor? {
        colors[letter].map {
            NSColor(srgbRed: CGFloat($0 >> 16 & 0xFF) / 255, green: CGFloat($0 >> 8 & 0xFF) / 255, blue: CGFloat($0 & 0xFF) / 255, alpha: 1)
        }
    }

    // MARK: Writing

    /// The owl in this format, to start from. Two frames of each state show how it's built; all of
    /// them are a thousand lines of nearly the same.
    @MainActor
    static func owlTemplate(framesPerState: Int = 2) -> String {
        let states: [(State, AgentCharacter)] = [
            (.working, .manager(.working)), (.waiting, .manager(.waiting)), (.done, .manager(.done)),
            (.idle, .manager(.idle)), (.background, .manager(.background)), (.worker, .worker),
        ]
        let lists = states.map { state, character in
            let frames = character.frames.prefix(framesPerState).map { frame in
                let rows = character.grid(of: frame).map { "        \"\($0)\"" }.joined(separator: ",\n")
                return "      { \"ms\": \(Int((frame.duration * 1000).rounded())), \"rows\": [\n\(rows)\n      ] }"
            }
            return "    \"\(state.rawValue)\": [\n\(frames.joined(separator: ",\n"))\n    ]"
        }
        return "{\n  \"name\": \"Owl\",\n  \"colors\": {},\n  \"states\": {\n\(lists.joined(separator: ",\n"))\n  }\n}\n"
    }
}

/// Everything about a character in one picture, for whoever draws it to look at: every frame
/// large on a grid, and each state at the size it has in the notch.
@MainActor
enum CharacterSheet {
    private static let pixel = 10
    private static let gap = 14
    private static let left = 110

    static func png(of pack: CharacterPack) -> Data? {
        let rows: [(String, AgentCharacter, [AgentCharacter.Frame])] = CharacterPack.State.allCases.compactMap { state in
            guard pack.states[state] != nil else { return nil }
            let character: AgentCharacter = switch state {
            case .working: .manager(.working)
            case .waiting: .manager(.waiting)
            case .done: .manager(.done)
            case .idle: .manager(.idle)
            case .background: .manager(.background)
            case .worker: .worker
            case .terminal: .terminal
            }
            return pack.frames(for: character).map { (state.rawValue, character, $0) }
        }
        let cell = (width: AgentCharacter.columns * pixel, height: AgentCharacter.rows * pixel)
        // Long states show their first eight frames: more would be too small to judge.
        let columns = min(8, rows.map(\.2.count).max() ?? 1)
        let width = left + columns * (cell.width + gap) + gap
        let height = rows.count * (cell.height + gap + 16) + gap
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        func write(_ text: String, x: Int, y: Int, size: CGFloat = 13) {
            text.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(white: 0.7, alpha: 1)])
        }

        for (index, (name, character, frames)) in rows.enumerated() {
            let y = height - (index + 1) * (cell.height + gap + 16) + 8
            write(name, x: gap, y: y + cell.height - 18)
            // As small as it really is on a Retina display; asleep, the frame it stays on.
            if let still = character.playsOnce ? frames.last : frames.first, let image = character.image(of: still, pack: pack) {
                context.draw(image, in: CGRect(x: gap, y: y + 50, width: 48, height: 42))
                write("real size", x: gap, y: y + 32, size: 10)
            }
            if frames.count > columns { write("+\(frames.count - columns) more frames", x: gap, y: y + 14, size: 10) }
            for (column, frame) in frames.prefix(columns).enumerated() {
                let origin = CGPoint(x: left + column * (cell.width + gap), y: y)
                let box = CGRect(origin: origin, size: CGSize(width: cell.width, height: cell.height))
                context.setFillColor(CGColor(gray: 0.09, alpha: 1))
                context.fill(box)
                if let image = character.image(of: frame, pack: pack) { context.draw(image, in: box) }
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.07))
                for x in 0...AgentCharacter.columns {
                    context.stroke(CGRect(x: box.minX + CGFloat(x * pixel), y: box.minY, width: 0, height: box.height), width: 1)
                }
                for row in 0...AgentCharacter.rows {
                    context.stroke(CGRect(x: box.minX, y: box.minY + CGFloat(row * pixel), width: box.width, height: 0), width: 1)
                }
                write("\(column) · \(Int((frame.duration * 1000).rounded())) ms", x: Int(origin.x), y: y - 15, size: 10)
            }
        }
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
