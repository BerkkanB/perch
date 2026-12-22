import AppKit

/// Ways for Claude to know about the `perch` command: a skill in the Claude Code setups you
/// connected, so "make Perch's notch narrower" just works, or a prompt to paste anywhere.
enum ClaudeSkill {
    static let setupPrompt = """
    Help me set up Perch, the Mac app that shows my Claude Code sessions beside the camera notch. \
    Run `~/.perch/bin/perch guide` first and follow it. Then ask me how I'd like it to look and behave.
    """

    static let characterPrompt = """
    Draw me a character for Perch, the Mac app that shows my Claude Code sessions beside the camera \
    notch. Run `~/.perch/bin/perch guide` first and follow it. Then ask me who or what it should be.
    """

    @MainActor
    static func copy(_ prompt: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
    }

    // MARK: The skill

    /// Ours carries this, so a skill of the same name that you wrote is left alone.
    private static let marker = "<!-- Written by Perch. Turn it off in Perch's Settings, under Agents. -->"

    static let text = """
    ---
    name: perch
    description: Set up or change Perch, the Mac app that shows Claude Code sessions beside the camera notch, keeps the Mac awake and has the StandBy clock, or draw a character for it. Use when the user asks to change how Perch looks or behaves, or wants their own Perch character or mascot.
    ---
    \(marker)

    Run `~/.perch/bin/perch guide` and follow what it says.

    """

    static func file(in folder: URL) -> URL { folder.appendingPathComponent("skills/perch/SKILL.md") }

    static func isInstalled(in folder: URL) -> Bool {
        (try? String(contentsOf: file(in: folder), encoding: .utf8))?.contains(marker) == true
    }

    static func install(in folder: URL) throws {
        let file = file(in: folder)
        guard isInstalled(in: folder) || !FileManager.default.fileExists(atPath: file.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "\(ClaudeConfigs.displayName(of: folder)) already has a skill named perch that isn't from this app.",
            ])
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Only the file, and its folder if nothing else is in it.
    static func remove(from folder: URL) throws {
        guard isInstalled(in: folder) else { return }
        let file = file(in: folder)
        try FileManager.default.removeItem(at: file)
        let directory = file.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
