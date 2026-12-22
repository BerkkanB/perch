import Foundation

/// `~/.perch/bin/perch`: what Claude uses when you ask it to set Perch up or to draw you a
/// character. It's this app started with "cli", so it knows the same settings and draws with the
/// same code; it saves, tells the running app, and exits.
@MainActor
enum PerchCommand {
    nonisolated static let url = ClaudeCodeIntegration.perchDirectory.appendingPathComponent("bin/perch")
    private nonisolated static let changed = Notification.Name("com.berkkanbutun.perch.settings-changed")

    // MARK: In the app

    /// Writes the command for where this copy of Perch is. Not from a build folder.
    static func install() {
        guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executableURL else { return }
        let script = "#!/bin/sh\n# Written by Perch. Run \"perch guide\" for what it does.\nexec \(PrivilegedAccess.shellQuote(executable.path)) cli \"$@\"\n"
        guard (try? String(contentsOf: url, encoding: .utf8)) != script else { return }
        do {
            try ClaudeCodeIntegration.ensurePerchDirectory()
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch {
            debugLog(.setup, "installing the command failed", ["error": .error(error)])
        }
    }

    /// Anyone could post this; all it does is have the app read its own settings again.
    static func onChange(_ action: @escaping @MainActor () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }

    // MARK: In the terminal

    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Runs one command and returns the exit code.
    static func run(_ arguments: [String]) -> Int32 {
        do {
            print(try output(of: arguments, prefs: Preferences()))
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    static func output(of arguments: [String], prefs: Preferences, characters: URL = CharacterLibrary.directory) throws -> String {
        let rest = Array(arguments.dropFirst())
        switch arguments.first {
        case "guide": return ClaudeGuide.text
        case "settings": return table(of: prefs)
        case "get": return try get(rest, prefs: prefs)
        case "set": return try set(rest, prefs: prefs, characters: characters)
        case "character": return try character(rest, prefs: prefs, directory: characters)
        default: return usage
        }
    }

    private static let usage = """
    perch guide                          how to set Perch up and draw characters, for Claude
    perch settings                       every setting, its value and what it takes
    perch get <setting>
    perch set <setting> <value> [...]    several pairs at once are fine
    perch character list
    perch character template             the owl as a file to start from
    perch character check <file>
    perch character render <file> <png>  every frame in one picture
    perch character use <name>           owls, dots, or one from "list"
    """

    static func table(of prefs: Preferences) -> String {
        SettingsOption.all.map { "\($0.name) = \($0.get(prefs))\n    \($0.summary). Takes: \($0.accepts)." }.joined(separator: "\n")
    }

    private static func option(_ name: String) throws -> SettingsOption {
        guard let option = SettingsOption.named(name) else {
            throw Failure("There's no setting \"\(name)\" here. \"perch settings\" lists them. What StandBy asks before it closes, shortcuts and permissions are only in Perch's Settings window.")
        }
        return option
    }

    private static func get(_ arguments: [String], prefs: Preferences) throws -> String {
        guard let name = arguments.first else { throw Failure("Which one? perch get <setting>") }
        return try option(name).get(prefs)
    }

    /// All of them or none: a mistake in the third pair doesn't leave the first two changed.
    private static func set(_ arguments: [String], prefs: Preferences, characters: URL) throws -> String {
        guard !arguments.isEmpty, arguments.count.isMultiple(of: 2) else { throw Failure("Use: perch set <setting> <value> [<setting> <value> ...]") }
        let pairs = try stride(from: 0, to: arguments.count, by: 2).map { (try option(arguments[$0]), arguments[$0 + 1]) }
        let before = pairs.map { $0.0.get(prefs) }
        do {
            for (option, value) in pairs {
                if option.name == "character" { try requireCharacter(value, in: characters) }
                try option.set(prefs, value)
            }
        } catch {
            for (pair, old) in zip(pairs, before) { try? pair.0.set(prefs, old) }
            throw error
        }
        guard save() else {
            throw Failure("Nothing was changed: macOS didn't let this command save settings. That's what happens in a sandbox, so run it again outside of it.")
        }
        tellApp()
        return zip(pairs, before).map { "\($0.0.name): \($1) -> \($0.0.get(prefs))" }.joined(separator: "\n")
    }

    private static func character(_ arguments: [String], prefs: Preferences, directory: URL) throws -> String {
        switch (arguments.first, arguments.count) {
        case ("list", 1):
            let own = CharacterLibrary.files(in: directory).map { $0.deletingPathExtension().lastPathComponent }.sorted()
            return (["owls", "dots"] + own).map { $0 == prefs.character ? "\($0) (in use)" : $0 }.joined(separator: "\n")
        case ("template", 1):
            return CharacterPack.owlTemplate()
        case ("check", 2):
            let pack = try read(arguments[1])
            return (["\(pack.name) is fine."] + pack.hints.map { "Hint: \($0)" }).joined(separator: "\n")
        case ("render", 3):
            let pack = try read(arguments[1])
            guard let png = CharacterSheet.png(of: pack) else { throw Failure("Couldn't draw the picture.") }
            try png.write(to: URL(fileURLWithPath: arguments[2]))
            return (["Wrote \(arguments[2]). Look at it."] + pack.hints.map { "Hint: \($0)" }).joined(separator: "\n")
        case ("use", 2):
            return try set(["character", arguments[1]], prefs: prefs, characters: directory)
        default:
            throw Failure(usage)
        }
    }

    private static func requireCharacter(_ name: String, in directory: URL) throws {
        guard !["owls", "dots"].contains(name) else { return }
        guard CharacterLibrary.isName(name) else { throw Failure("A character's name is letters, digits, - and _.") }
        _ = try read(directory.appendingPathComponent("\(name).json").path)
    }

    private static func read(_ path: String) throws -> CharacterPack {
        guard let data = FileManager.default.contents(atPath: path) else { throw Failure("Can't read \(path).") }
        return try CharacterPack(data: data)
    }

    /// Hands the new values to macOS, so the app finds them when it looks. False when it doesn't
    /// take them; reading them back here wouldn't tell, since this process has its own copy.
    private static func save() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    private static func tellApp() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }
}
