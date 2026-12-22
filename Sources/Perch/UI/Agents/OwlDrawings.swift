import CoreGraphics
import Foundation

/// The owls' parts and moves. The grid is 16×14; the body stands on columns 3–12, with the wings
/// and whatever they hold on either side.
extension AgentCharacter {
    // MARK: Parts

    private static let body = Part(rows: [
        "B........B",
        "BB......BB",
        "BBBBBBBBBB",
        "BBBBBBBBBB",
        "BBBBBBBBBB",
        "BBBBBBBBBB",
        "BBBBBBBBBB",
        "BBPPPPPPBB",
        ".BPPPPPPB.",
        "..BBBBBB..",
    ], x: 3, y: 3)
    private static let feet = Part(rows: ["YY..YY", "YY..YY"], x: 5, y: 12)
    private static let leftFootUp = Part(rows: ["YY..YY", "....YY"], x: 5, y: 12)
    private static let rightFootUp = Part(rows: ["YY..YY", "YY...."], x: 5, y: 12)
    private static let beak = Part(rows: ["YY", "YY"], x: 7, y: 8)
    private static let tie = Part(rows: ["RR", "RR", "RR"], x: 7, y: 10)

    private static let leftWing = Part(rows: ["D", "D", "D", "D"], x: 2, y: 7)
    private static let rightWing = Part(rows: ["D", "D", "D", "D"], x: 13, y: 7)
    private static let leftWingUp = Part(rows: ["D..", "DD.", ".DD"], x: 0, y: 5)
    private static let rightWingUp = Part(rows: ["..D", ".DD", "DD."], x: 13, y: 5)
    private static let leftWingOut = Part(rows: ["DDD", ".DD"], x: 0, y: 8)
    private static let rightWingOut = Part(rows: ["DDD", "DD."], x: 13, y: 8)

    private static let glasses = Part(rows: [
        "WWWW..WWWW",
        "WKKWWWWKKW",
        "WKKW..WKKW",
        "WWWW..WWWW",
    ], x: 3, y: 5)
    /// Looking at what the right wing holds.
    private static let glassesAside = Part(rows: [
        "WWWW..WWWW",
        "WBKWWWWBKW",
        "WBKW..WBKW",
        "WWWW..WWWW",
    ], x: 3, y: 5)
    private static let glassesShut = Part(rows: [
        "WWWW..WWWW",
        "WBBWWWWBBW",
        "WKKW..WKKW",
        "WWWW..WWWW",
    ], x: 3, y: 5)

    private static let eyes = Part(rows: ["WWW..WWW", "WKW..WKW", "WKW..WKW"], x: 4, y: 5)
    private static let eyesShut = Part(rows: ["DDD..DDD"], x: 4, y: 7)

    private static let clipboard = Part(rows: ["SSS", "LLL", "LSL", "LLL", "LSL"], x: 13, y: 7)
    private static let mug = Part(rows: ["MM.", "MMM", "MM."], x: 13, y: 9)
    private static let steam = Part(rows: ["S.", ".S"], x: 13, y: 6)
    private static let bang = Part(rows: ["YY", "YY", "..", "YY"], x: 7, y: 0)
    private static let snoreSmall = Part(rows: ["WW", "WW"], x: 13, y: 3)
    private static let snore = Part(rows: ["WWWW", "..W.", ".W..", "WWWW"], x: 12, y: 0)

    private static let laptop = Part(rows: ["LLLLLLLL", "LLLSSLLL", "LLLSSLLL", "LLLLLLLL", "SSSSSSSS"], x: 4, y: 9)
    private static let laptopLit = Part(rows: ["LLLLLLLL", "LLLWWLLL", "LLLWWLLL", "LLLLLLLL", "SSSSSSSS"], x: 4, y: 9)
    private static let leftTip = Part(rows: ["DD"], x: 2, y: 12)
    private static let rightTip = Part(rows: ["DD"], x: 12, y: 12)

    private static let screen = Part(rows: [
        "LLLLLLLLLLLL",
        "LKKKKKKKKKKL",
        "LKGKKKKKKKKL",
        "LKKGKKKKKKKL",
        "LKGKKKKKKKKL",
        "LKKKKKKKKKKL",
        "LLLLLLLLLLLL",
    ], x: 2, y: 5)
    private static let screenLegs = Part(rows: ["SS....SS", "SS....SS"], x: 4, y: 12)
    private static let cursor = Part(rows: ["GGG"], x: 7, y: 9)

    /// The owl standing still with nothing in its wings, for an icon.
    static let portrait: CGImage? = AgentCharacter.manager(.working).image(
        of: Frame(parts: [feet, body, glasses, beak, tie, leftWing, rightWing], duration: 0)
    )

    // MARK: Moves

    var frames: [Frame] {
        typealias C = AgentCharacter
        /// The manager, `lift` pixels off its feet's usual place.
        func manager(_ holding: Part..., face: Part = C.glasses, feet: Part = C.feet, lift: Int = 0) -> [Part] {
            [feet] + ([C.body, face, C.beak, C.tie] + holding).map { $0.moved(0, -lift) }
        }

        switch self {
        case .manager(.working):
            // Paces on the spot, checking the list on the clipboard.
            return [
                Frame(parts: manager(C.leftWing, C.clipboard), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, feet: C.leftFootUp, lift: 1), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, feet: C.rightFootUp, lift: 1), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, face: C.glassesAside), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, face: C.glassesAside, feet: C.leftFootUp, lift: 1), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, face: C.glassesAside), duration: 0.16),
                Frame(parts: manager(C.leftWing, C.clipboard, face: C.glassesAside, feet: C.rightFootUp, lift: 1), duration: 0.16),
            ]
        case .manager(.waiting):
            // Waves at you.
            return [
                Frame(parts: manager(C.leftWing, C.rightWingUp) + [C.bang], duration: 0.17),
                Frame(parts: manager(C.leftWing, C.rightWingOut) + [C.bang], duration: 0.17),
                Frame(parts: manager(C.leftWing, C.rightWingUp) + [C.bang], duration: 0.17),
                Frame(parts: manager(C.leftWing, C.rightWingOut) + [C.bang], duration: 0.17),
                Frame(parts: manager(C.leftWing, C.rightWingUp), duration: 0.17),
                Frame(parts: manager(C.leftWing, C.rightWingOut), duration: 0.17),
            ]
        case .manager(.done):
            // Flutters up for joy now and then.
            func flutter(_ lift: Int, up: Bool) -> [Part] {
                manager(up ? C.leftWingUp : C.leftWingOut, up ? C.rightWingUp : C.rightWingOut)
                    .map { $0.moved(0, -lift) }
            }
            let rest = manager(C.leftWing, C.rightWing)
            return [
                Frame(parts: flutter(0, up: true), duration: 0.09), Frame(parts: flutter(1, up: false), duration: 0.09),
                Frame(parts: flutter(2, up: true), duration: 0.09), Frame(parts: flutter(3, up: false), duration: 0.09),
                Frame(parts: flutter(3, up: true), duration: 0.09), Frame(parts: flutter(2, up: false), duration: 0.09),
                Frame(parts: flutter(1, up: true), duration: 0.09), Frame(parts: flutter(0, up: false), duration: 0.09),
                Frame(parts: rest, duration: 1.3),
                Frame(parts: manager(C.leftWing, C.rightWing, face: C.glassesShut), duration: 0.12),
                Frame(parts: rest, duration: 1.1),
            ]
        case .manager(.idle):
            // Dozes, sunk onto its feet, rising a little with each breath; the z floats up.
            func asleep(_ lift: Int, _ z: Part...) -> [Part] {
                manager(C.leftWing, C.rightWing, face: C.glassesShut, lift: lift) + z
            }
            return [
                Frame(parts: asleep(-1), duration: 0.4),
                Frame(parts: asleep(-1, C.snoreSmall), duration: 0.3),
                Frame(parts: asleep(0, C.snoreSmall.moved(1, -1)), duration: 0.3),
                Frame(parts: asleep(0, C.snoreSmall.moved(0, -2)), duration: 0.3),
                Frame(parts: asleep(0, C.snore), duration: 0.45),
                Frame(parts: asleep(-1, C.snore), duration: 0.45),
            ]
        case .manager(.background):
            // Coffee, while the workers work.
            return [
                Frame(parts: manager(C.leftWing, C.mug, C.steam), duration: 0.25),
                Frame(parts: manager(C.leftWing, C.mug, C.steam.moved(1, -1)), duration: 0.25),
                Frame(parts: manager(C.leftWing, C.mug, C.steam.moved(0, -2)), duration: 0.25),
                Frame(parts: manager(C.leftWing, C.mug, C.steam), duration: 0.25),
                Frame(parts: manager(C.leftWing, C.mug, C.steam.moved(1, -1), face: C.glassesAside), duration: 0.25),
                Frame(parts: manager(C.leftWing, C.mug, C.steam.moved(0, -2), face: C.glassesAside), duration: 0.25),
                // A sip: up to the beak, and back.
                Frame(parts: manager(C.leftWing, C.mug.moved(-2, 0), face: C.glassesAside), duration: 0.12),
                Frame(parts: manager(C.leftWing, C.rightWing, C.mug.moved(-5, 0), face: C.glassesShut), duration: 0.5),
                Frame(parts: manager(C.leftWing, C.mug.moved(-2, 0)), duration: 0.12),
            ]
        case .worker:
            func typing(_ eyes: Part, _ laptop: Part, left: Bool) -> [Part] {
                [C.body, eyes, C.beak.moved(0, -1), laptop, C.leftTip.moved(0, left ? -1 : 0), C.rightTip.moved(0, left ? 0 : -1)]
            }
            // Two rounds of typing, then a blink; the laptop's light changes more slowly.
            return (0..<16).map { step in
                Frame(
                    parts: typing(step == 15 ? C.eyesShut : C.eyes, step / 4 % 2 == 0 ? C.laptop : C.laptopLit, left: step % 2 == 0),
                    duration: 0.1
                )
            }
        case .terminal:
            return [
                Frame(parts: [C.screenLegs, C.screen, C.cursor], duration: 0.4),
                Frame(parts: [C.screenLegs, C.screen], duration: 0.4),
            ]
        }
    }
}
