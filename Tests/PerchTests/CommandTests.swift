import XCTest
@testable import Perch

final class CharacterPackTests: XCTestCase {
    private func pack(_ json: String) throws -> CharacterPack { try CharacterPack(data: Data(json.utf8)) }

    private func problems(_ json: String) -> [String] {
        do {
            _ = try pack(json)
            return []
        } catch {
            return (error as? CharacterPack.Problems)?.list ?? ["\(error)"]
        }
    }

    @MainActor
    func testTheOwlSurvivesTheTripThroughAFile() throws {
        let owl = try pack(CharacterPack.owlTemplate(framesPerState: .max))
        XCTAssertEqual(owl.name, "Owl")
        XCTAssertNoThrow(try pack(CharacterPack.owlTemplate()), "the short one is a whole file too")
        for character in AgentCharacter.all where character != .terminal {
            let frames = try XCTUnwrap(owl.frames(for: character))
            XCTAssertEqual(frames.map(character.grid), character.frames.map(character.grid), "\(character)")
        }
        XCTAssertNil(owl.frames(for: .terminal), "Perch's own terminal")
        XCTAssertTrue(owl.hints.isEmpty)
        XCTAssertNotNil(CharacterSheet.png(of: owl))
    }

    func testABadFileSaysEverythingThatsWrong() {
        let list = problems(##"{"name":"","colors":{"ab":"#fff","O":"orange"},"states":{"wrking":[],"working":[{"ms":10,"rows":["XX","X"]}]}}"##)
        XCTAssertEqual(list.count, 7, list.joined(separator: "\n"))
        XCTAssertTrue(problems("{").first?.hasPrefix("Not valid JSON") == true)
        XCTAssertEqual(problems(#"{"name":"A","states":{}}"#), ["states.working is required."])
        let wide = String(repeating: "B", count: 17)
        XCTAssertEqual(problems(#"{"name":"A","states":{"working":[{"ms":100,"rows":["\#(wide)"]}]}}"#).count, 1)
        XCTAssertFalse(problems(String(repeating: " ", count: CharacterPack.maxBytes + 1)).isEmpty)
    }

    func testStandsOnTheGroundInTheMiddle() throws {
        let small = try pack(#"{"name":"A","states":{"working":[{"ms":100,"rows":["BB","BB"]},{"ms":100,"rows":["B."]}]}}"#)
        let frames = try XCTUnwrap(small.frames(for: .manager(.working)))
        XCTAssertEqual(frames[0].parts[0].x, 7)
        XCTAssertEqual(frames[0].parts[0].y, 12)
        XCTAssertEqual(frames[1].parts[0].y, 13)
        XCTAssertEqual(small.frames(for: .manager(.idle))?.count, 1, "at rest it stands still")
        XCTAssertEqual(small.frames(for: .manager(.waiting))?.count, 2, "what isn't drawn looks like working")
    }

    func testSaysWhenStatesCantBeToldApart() throws {
        let plain = try pack(##"{"name":"A","colors":{"O":"#FF0000"},"states":{"working":[{"ms":100,"rows":["O"]},{"ms":100,"rows":["O"]}]}}"##)
        XCTAssertTrue(plain.hints.contains { $0.contains("look the same") })
        let tinted = try pack(#"{"name":"A","states":{"working":[{"ms":100,"rows":["B"]},{"ms":100,"rows":["B"]}]}}"#)
        XCTAssertFalse(tinted.hints.contains { $0.contains("look the same") })
    }

    /// An orange cat's scarf in the state's color disappears in "waiting", which is orange too.
    func testSaysWhenAStateColorVanishesIntoTheCharacter() throws {
        func waiting(_ color: String) throws -> [String] {
            try pack(##"{"name":"A","colors":{"O":"\##(color)"},"states":{"working":[{"ms":100,"rows":["OB"]},{"ms":100,"rows":["OB"]}]}}"##)
                .hints.filter { $0.hasPrefix("In \"waiting\"") }
        }
        XCTAssertEqual(try waiting("#FF8A1F").count, 1)
        XCTAssertEqual(try waiting("#3050C0").count, 0)
    }

    func testNamesAreSafeOnACommandLineAndAsFiles() {
        XCTAssertTrue(CharacterLibrary.isName("my-fox_2"))
        for name in ["../x", "a b", "", "owls", "Dots", "a/b", ".hidden", "a;b"] { XCTAssertFalse(CharacterLibrary.isName(name), name) }
    }
}

final class PerchCommandTests: XCTestCase {
    @MainActor
    private func makePrefs() throws -> Preferences {
        Preferences(defaults: UserDefaults.forTest())
    }

    @MainActor
    func testEveryOptionTakesItsOwnValueAndRefusesNonsense() throws {
        let prefs = try makePrefs()
        XCTAssertEqual(Set(SettingsOption.all.map(\.name)).count, SettingsOption.all.count)
        for option in SettingsOption.all {
            let value = option.get(prefs)
            XCTAssertNoThrow(try option.set(prefs, value), option.name)
            XCTAssertEqual(option.get(prefs), value, option.name)
            XCTAssertThrowsError(try option.set(prefs, "no such/value"), option.name)
        }
    }

    @MainActor
    func testSetsAllOrNothing() throws {
        let prefs = try makePrefs()
        let output = try PerchCommand.output(of: ["set", "notch.width", "180", "sessions.sort", "name"], prefs: prefs)
        XCTAssertEqual(output, "notch.width: 230 -> 180\nsessions.sort: needsYou -> name")
        XCTAssertThrowsError(try PerchCommand.output(of: ["set", "notch.width", "300", "notch.event-seconds", "9"], prefs: prefs))
        XCTAssertEqual(prefs.notchWing, 180, "the first of the two is put back")
        XCTAssertThrowsError(try PerchCommand.output(of: ["set", "notch.width"], prefs: prefs))
    }

    @MainActor
    func testWhatProtectsYouIsntHere() throws {
        let names = SettingsOption.all.map(\.name).joined(separator: " ").lowercased()
        for word in ["auth", "touch", "password", "lock", "permission", "accessibility"] { XCTAssertFalse(names.contains(word), word) }
        // Changing every option leaves them as they were.
        let prefs = try makePrefs()
        for option in SettingsOption.all { for value in ["off", "0", "never"] { try? option.set(prefs, value) } }
        XCTAssertTrue(prefs.standbyRequiresAuth)
        XCTAssertEqual(prefs.standbyLockAfterMinutes, 10)
    }

    @MainActor
    func testOnlyACharacterThatWorksCanBeUsed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try CharacterPack.owlTemplate().write(to: folder.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        try "{".write(to: folder.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        let prefs = try makePrefs()
        func run(_ arguments: String...) throws -> String { try PerchCommand.output(of: ["character"] + arguments, prefs: prefs, characters: folder) }

        _ = try run("use", "mine")
        XCTAssertEqual(prefs.character, "mine")
        XCTAssertThrowsError(try run("use", "broken"))
        XCTAssertThrowsError(try run("use", "missing"))
        XCTAssertEqual(prefs.character, "mine")
        XCTAssertEqual(try run("list"), "owls\ndots\nbroken\nmine (in use)")
        _ = try run("use", "dots")
        XCTAssertFalse(prefs.showsOwls)
        _ = try run("use", "owls")
        XCTAssertNil(prefs.ownCharacter)
    }

    func testTheSkillLeavesOthersAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = ClaudeSkill.file(in: folder)
        try ClaudeSkill.install(in: folder)
        XCTAssertTrue(ClaudeSkill.isInstalled(in: folder))
        try ClaudeSkill.remove(from: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "mine".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ClaudeSkill.install(in: folder))
        try ClaudeSkill.remove(from: folder)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "mine")
    }

    @MainActor
    func testTheGuideKeepsToTheRealLimits() {
        XCTAssertTrue(ClaudeGuide.text.contains("At most \(AgentCharacter.columns) wide and \(AgentCharacter.rows) high"))
        XCTAssertTrue(ClaudeGuide.text.contains("At most \(CharacterPack.maxFrames) frames"))
        XCTAssertTrue(ClaudeGuide.text.contains("\(CharacterPack.milliseconds.lowerBound) to \(CharacterPack.milliseconds.upperBound)"))
        for state in CharacterPack.State.allCases { XCTAssertTrue(ClaudeGuide.text.contains("\(state.rawValue)"), state.rawValue) }
    }
}
