import Foundation
import Observation

/// Connects Claude Code to Perch by adding hooks and a status line to `settings.json` in each
/// configuration folder you pick (`~/.claude`, and others used through `CLAUDE_CONFIG_DIR`; see
/// `ClaudeConfigs`).
///
/// Every entry Perch adds runs `~/.perch/bin/perch-hook`, which is how Perch finds (and removes)
/// its own entries; everything else in the file is left as it was. The file is backed up to
/// `~/.perch/backups` before each change. A status line the user already had keeps working:
/// Perch saves its command and `perch-hook statusline` runs it.
@MainActor
@Observable
final class ClaudeCodeIntegration {
    /// Every configuration folder found, `~/.claude` first.
    private(set) var folders: [URL] = [ClaudeConfigs.standard]
    /// The folders Perch is connected to.
    private(set) var connected: Set<URL> = []
    private(set) var lastError: String?

    /// Connected to at least one.
    var isConnected: Bool { !connected.isEmpty }

    func isConnected(_ folder: URL) -> Bool { connected.contains(folder.standardizedFileURL) }

    nonisolated static let perchDirectory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".perch")
    nonisolated static let helperURL = perchDirectory.appendingPathComponent("bin/perch-hook")

    nonisolated static func settingsURL(in folder: URL) -> URL {
        folder.appendingPathComponent("settings.json")
    }

    /// Events Perch listens to. Tool events take a matcher; the rest don't.
    nonisolated static let toolEvents = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"]
    nonisolated static let otherEvents = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "SessionEnd"]

    func refresh() {
        folders = ClaudeConfigs.all().map(\.standardizedFileURL)
        connected = Set(folders.filter { Self.containsPerch((try? Self.readSettings(in: $0)) ?? [:]) })
    }

    func connect(_ folder: URL = ClaudeConfigs.standard) {
        do {
            try Self.ensurePerchDirectory()
            try installHelper()
            var settings = try Self.readSettings(in: folder)
            try backUp(folder)

            if let existing = Self.statusLineCommand(in: settings), !existing.contains("perch-hook") {
                try existing.write(to: ClaudeConfigs.statusLineChain(for: folder, in: Self.perchDirectory), atomically: true, encoding: .utf8)
            }
            settings = Self.addingPerch(to: settings, helperPath: Self.helperURL.path)
            try Self.writeSettings(settings, in: folder)
            lastError = nil
            debugLog(.setup, "connected", ["standard folder": .flag(Self.isStandard(folder))])
        } catch {
            lastError = error.localizedDescription
            debugLog(.setup, "connect failed", ["standard folder": .flag(Self.isStandard(folder)), "error": .error(error)])
        }
        refresh()
    }

    private static func isStandard(_ folder: URL) -> Bool {
        folder.standardizedFileURL == ClaudeConfigs.standard.standardizedFileURL
    }

    func disconnect(_ folder: URL = ClaudeConfigs.standard) {
        do {
            var settings = try Self.readSettings(in: folder)
            try backUp(folder)
            let chain = ClaudeConfigs.statusLineChain(for: folder, in: Self.perchDirectory)
            let chained = try? String(contentsOf: chain, encoding: .utf8)
            settings = Self.removingPerch(from: settings, restoringStatusLine: chained?.trimmingCharacters(in: .whitespacesAndNewlines))
            try Self.writeSettings(settings, in: folder)
            try? FileManager.default.removeItem(at: chain)
            try ClaudeSkill.remove(from: folder)
            lastError = nil
            debugLog(.setup, "disconnected", ["standard folder": .flag(Self.isStandard(folder))])
        } catch {
            lastError = error.localizedDescription
            debugLog(.setup, "disconnect failed", ["standard folder": .flag(Self.isStandard(folder)), "error": .error(error)])
        }
        refresh()
    }

    /// Keeps the installed helper in step with the one in this build of Perch.
    func updateInstalledHelperIfNeeded() {
        guard isConnected, let bundled = Self.bundledHelperURL else { return }
        let installed = Self.helperURL
        let same = FileManager.default.contentsEqual(atPath: bundled.path, andPath: installed.path)
        if !same { try? installHelper() }
    }

    /// Adds the events this version of Perch listens to that the one you connected with didn't.
    func addMissingEventsIfNeeded() {
        for folder in connected {
            guard let settings = try? Self.readSettings(in: folder) else { continue }
            let missing = Self.missingEvents(in: settings)
            guard !missing.isEmpty else { continue }
            do {
                try backUp(folder)
                try Self.writeSettings(Self.addingHooks(for: missing, to: settings, helperPath: Self.helperURL.path), in: folder)
                debugLog(.setup, "added missing hooks", ["count": .number(missing.count)])
            } catch {
                lastError = error.localizedDescription
                debugLog(.setup, "adding missing hooks failed", ["error": .error(error)])
            }
        }
        refresh()
    }

    // MARK: Settings edits (pure, so they can be tested)

    nonisolated static func missingEvents(in settings: [String: Any]) -> [String] {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return (toolEvents + otherEvents).filter { event in
            !(hooks[event] as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains(where: isPerch)
            }
        }
    }

    nonisolated static func command(helperPath: String, _ argument: String) -> String {
        "\(PrivilegedAccess.shellQuote(helperPath)) \(argument)"
    }

    nonisolated static func addingPerch(to settings: [String: Any], helperPath: String) -> [String: Any] {
        let cleaned = removingPerch(from: settings, restoringStatusLine: nil, keepStatusLine: true)
        var settings = addingHooks(for: toolEvents + otherEvents, to: cleaned, helperPath: helperPath)
        settings["statusLine"] = ["type": "command", "command": command(helperPath: helperPath, "statusline")]
        return settings
    }

    nonisolated static func addingHooks(for events: [String], to settings: [String: Any], helperPath: String) -> [String: Any] {
        var settings = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]

        for event in events {
            var handler: [String: Any] = ["type": "command", "command": command(helperPath: helperPath, "claude")]
            // A permission request waits for the notch; everything else must be quick.
            handler["timeout"] = event == "PermissionRequest" ? 600 : 5
            var group: [String: Any] = ["hooks": [handler]]
            if toolEvents.contains(event) { group["matcher"] = "*" }
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.append(group)
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        return settings
    }

    nonisolated static func removingPerch(
        from settings: [String: Any],
        restoringStatusLine previous: String?,
        keepStatusLine: Bool = false
    ) -> [String: Any] {
        var settings = settings
        if var hooks = settings["hooks"] as? [String: Any] {
            for (event, value) in hooks {
                guard let groups = value as? [[String: Any]] else { continue }
                let kept: [[String: Any]] = groups.compactMap { group in
                    var group = group
                    let handlers = (group["hooks"] as? [[String: Any]] ?? []).filter { !isPerch($0) }
                    guard !handlers.isEmpty else { return nil }
                    group["hooks"] = handlers
                    return group
                }
                hooks[event] = kept.isEmpty ? nil : kept
            }
            settings["hooks"] = hooks.isEmpty ? nil : hooks
        }
        if !keepStatusLine, let statusLine = settings["statusLine"] as? [String: Any], isPerch(statusLine) {
            if let previous, !previous.isEmpty {
                settings["statusLine"] = ["type": "command", "command": previous]
            } else {
                settings["statusLine"] = nil
            }
        }
        return settings
    }

    nonisolated static func containsPerch(_ settings: [String: Any]) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { value in
            (value as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains(where: isPerch)
            }
        }
    }

    nonisolated static func statusLineCommand(in settings: [String: Any]) -> String? {
        (settings["statusLine"] as? [String: Any])?["command"] as? String
    }

    nonisolated private static func isPerch(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.contains("perch-hook") == true
    }

    // MARK: Files

    nonisolated static func ensurePerchDirectory() throws {
        let manager = FileManager.default
        for directory in [perchDirectory, perchDirectory.appendingPathComponent("bin"), perchDirectory.appendingPathComponent("backups")] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: perchDirectory.path)
    }

    /// The helper inside the app bundle (or next to a debug build).
    nonisolated static var bundledHelperURL: URL? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/perch-hook"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("perch-hook"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func installHelper() throws {
        guard let bundled = Self.bundledHelperURL else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "perch-hook is missing from this build of Perch."])
        }
        let manager = FileManager.default
        let target = Self.helperURL
        let temporary = target.appendingPathExtension("new")
        try? manager.removeItem(at: temporary)
        try manager.copyItem(at: bundled, to: temporary)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
        _ = try manager.replaceItemAt(target, withItemAt: temporary)
    }

    private func backUp(_ folder: URL) throws {
        let settingsURL = Self.settingsURL(in: folder)
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let name = folder.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let backup = Self.perchDirectory.appendingPathComponent("backups/\(name)-settings-\(stamp).json")
        try FileManager.default.copyItem(at: settingsURL, to: backup)
    }

    nonisolated static func readSettings(in folder: URL) throws -> [String: Any] {
        let settingsURL = settingsURL(in: folder)
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        let data = try Data(contentsOf: settingsURL)
        guard !data.isEmpty else { return [:] }
        guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "\(ClaudeConfigs.displayName(of: folder))/settings.json isn't a JSON object."])
        }
        return settings
    }

    nonisolated private static func writeSettings(_ settings: [String: Any], in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsURL(in: folder), options: .atomic)
    }
}
