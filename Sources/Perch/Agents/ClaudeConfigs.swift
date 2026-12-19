import Foundation

/// Claude Code's configuration folders on this Mac: `~/.claude`, and any other a `claude` runs
/// with through `CLAUDE_CONFIG_DIR`, such as a second account set up as
/// `alias claude-work='CLAUDE_CONFIG_DIR=~/.claude-work claude'`. Each has its own settings,
/// sessions and transcripts, so Perch connects to each one on its own.
enum ClaudeConfigs {
    static let home = URL(fileURLWithPath: NSHomeDirectory())
    static let standard = home.appendingPathComponent(".claude")

    /// `~/.claude` (whether or not it exists yet), then every `~/.claude-*` folder that Claude
    /// Code has used.
    static func all(in home: URL = home) -> [URL] {
        let manager = FileManager.default
        let others = ((try? manager.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { folder in
                guard folder.lastPathComponent.hasPrefix(".claude-"),
                      (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
                // Claude Code's own: it keeps settings, sessions or transcripts there.
                return ["settings.json", "sessions", "projects"].contains {
                    manager.fileExists(atPath: folder.appendingPathComponent($0).path)
                }
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return [home.appendingPathComponent(".claude")] + others
    }

    /// How a folder is shown: `~/.claude-work`.
    static func displayName(of folder: URL) -> String {
        "~/" + folder.lastPathComponent
    }

    /// The command that runs Claude Code with this folder.
    static func command(for folder: URL) -> String {
        folder.standardizedFileURL == standard.standardizedFileURL
            ? "claude"
            : "CLAUDE_CONFIG_DIR=~/\(folder.lastPathComponent) claude"
    }

    /// The status line Perch replaces in that folder's settings, saved for `perch-hook` to run.
    /// `perch-hook` finds it from `CLAUDE_CONFIG_DIR`, so the names must match its own.
    static func statusLineChain(for folder: URL, in perch: URL) -> URL {
        perch.appendingPathComponent(chainName(forConfigDirectory: folder.path))
    }

    /// Shared with `perch-hook`: `statusline-chain` for `~/.claude`, `statusline-chain-work` for
    /// `~/.claude-work`.
    static func chainName(forConfigDirectory path: String?) -> String {
        guard let path, !path.isEmpty else { return "statusline-chain" }
        let name = (path as NSString).lastPathComponent
        guard name != ".claude" else { return "statusline-chain" }
        let suffix = name.hasPrefix(".") ? String(name.dropFirst()) : name
        return "statusline-chain-" + suffix.replacingOccurrences(of: "/", with: "-")
    }
}
