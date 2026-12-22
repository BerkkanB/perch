import CryptoKit
import Foundation
import OSLog

/// A log for finding bugs, off unless you turn it on (Settings › About, or `PERCH_DEBUG_LOG=1`).
/// It goes to `~/Library/Logs/Perch/perch.log`, which Console also shows, and to the unified log.
///
/// It can't hold anything personal by construction: messages are fixed text (`StaticString`, so
/// nothing can be pasted in), and values are only what `LogValue` lets through: numbers,
/// durations, yes or no, Perch's own states, Claude Code's event names, and sessions as short
/// one-way tags. Never a prompt, a question, a command, a file, a folder, a title, another app's
/// name, an error's message or a password.
final class DebugLog: @unchecked Sendable {
    static let shared = DebugLog()

    enum Area: String, Sendable {
        case app, agents, notch, standby, awake, setup, updates
    }

    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Perch")
    static let file = directory.appendingPathComponent("perch.log")
    /// Past this the log starts over, keeping the previous one as perch.1.log.
    static let maxBytes: UInt64 = 5_000_000

    private let lock = NSLock()
    private var enabled = ProcessInfo.processInfo.environment["PERCH_DEBUG_LOG"] == "1"
    private let queue = DispatchQueue(label: "perch.debuglog", qos: .utility)
    private var handle: FileHandle?
    private let unified = Logger(subsystem: "com.berkkanbutun.perch", category: "debug")

    var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set {
            let changed = lock.withLock { () -> Bool in
                defer { enabled = newValue || ProcessInfo.processInfo.environment["PERCH_DEBUG_LOG"] == "1" }
                return enabled != newValue
            }
            if changed, newValue { write(.app, "debug log on", [:]) }
        }
    }

    #if DEBUG
    /// Tests catch the lines here instead of the file.
    var capture: ((String) -> Void)?
    #endif

    /// One line: the time, the area, the message and its values.
    func write(_ area: Area, _ message: StaticString, _ values: KeyValuePairs<StaticString, LogValue> = [:]) {
        guard isEnabled else { return }
        let fields = values.map { "\($0.key)=\($0.value.text)" }.joined(separator: " ")
        let text = fields.isEmpty ? "\(message)" : "\(message) \(fields)"
        #if DEBUG
        if let capture {
            capture("[\(area.rawValue)] \(text)")
            return
        }
        #endif
        unified.debug("[\(area.rawValue, privacy: .public)] \(text, privacy: .public)")
        let line = "\(Self.timestamp()) [\(area.rawValue)] \(text)\n"
        queue.async { self.append(line) }
    }

    /// The line `write` would give, for tests.
    static func line(_ message: StaticString, _ values: KeyValuePairs<StaticString, LogValue>) -> String {
        let fields = values.map { "\($0.key)=\($0.value.text)" }.joined(separator: " ")
        return fields.isEmpty ? "\(message)" : "\(message) \(fields)"
    }

    /// Deletes the log files.
    func clear() {
        queue.async {
            try? self.handle?.close()
            self.handle = nil
            for name in ["perch.log", "perch.1.log"] {
                try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(name))
            }
        }
    }

    private func append(_ line: String) {
        let manager = FileManager.default
        if handle == nil {
            try? manager.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !manager.fileExists(atPath: Self.file.path) {
                manager.createFile(atPath: Self.file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            handle = try? FileHandle(forWritingTo: Self.file)
            _ = try? handle?.seekToEnd()
        }
        guard let handle else { return }
        try? handle.write(contentsOf: Data(line.utf8))
        if let size = try? handle.offset(), size > Self.maxBytes {
            try? handle.close()
            self.handle = nil
            let previous = Self.directory.appendingPathComponent("perch.1.log")
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: Self.file, to: previous)
        }
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func timestamp() -> String {
        formatter.string(from: .now)
    }
}

/// Shorthand for `DebugLog.shared.write`.
func debugLog(_ area: DebugLog.Area, _ message: StaticString, _ values: KeyValuePairs<StaticString, LogValue> = [:]) {
    DebugLog.shared.write(area, message, values)
}

/// Perch's own states, which the log may write by name. Only enums whose cases carry no text.
protocol LogState {}
extension AgentSession.State: LogState {}
extension News.Rank: LogState {}
extension NotchModel.Phase: LogState {}
extension UpdateInstaller.Problem: LogState {}

/// A value the debug log may hold. There's no way to make one from free text: each kind says
/// what it holds and keeps only that.
struct LogValue: Sendable {
    let text: String

    private init(_ text: String) { self.text = text }

    static func number<T: BinaryInteger>(_ value: T) -> LogValue { LogValue(String(value)) }

    static func seconds(_ value: TimeInterval) -> LogValue { LogValue(String(format: "%.2fs", value)) }

    static func points(_ value: CGFloat) -> LogValue { LogValue(String(format: "%.0f", value)) }

    static func flag(_ value: Bool) -> LogValue { LogValue(value ? "yes" : "no") }

    /// A version number, digits and dots only.
    static func version(_ value: String?) -> LogValue {
        LogValue(String((value ?? "-").filter { $0.isASCII && ($0.isNumber || $0 == ".") }.prefix(20)))
    }

    /// Fixed text written in Perch's own code.
    static func word(_ value: StaticString) -> LogValue { LogValue("\(value)") }

    /// A session, a request or a subagent as 6 hex digits of its SHA-256: the same thing has the
    /// same tag through the log, and the tag leads back to nothing.
    static func tag(_ id: String?) -> LogValue {
        guard let id, !id.isEmpty else { return LogValue("-") }
        let digest = SHA256.hash(data: Data(id.utf8))
        return LogValue(digest.prefix(3).map { String(format: "%02x", $0) }.joined())
    }

    /// One of Perch's own enum cases, by its case name.
    static func state<T: LogState>(_ value: T?) -> LogValue {
        guard let value else { return LogValue("-") }
        // A case with associated values would print them; keep only the case name.
        let name = String(describing: value).prefix { $0.isLetter || $0.isNumber }
        return LogValue(name.isEmpty ? "?" : String(name))
    }

    /// A Claude Code hook event's name, if it's one Perch listens to; anything else is "other".
    static func event(_ name: String) -> LogValue {
        let known = ClaudeCodeIntegration.toolEvents + ClaudeCodeIntegration.otherEvents
        return LogValue(known.contains(name) ? name : "other")
    }

    /// How a session started (SessionStart's source), if it's one Claude Code names.
    static func source(_ value: String?) -> LogValue {
        guard let value else { return LogValue("-") }
        return LogValue(["startup", "resume", "clear", "compact"].contains(value) ? value : "other")
    }

    /// A tool's name if it's one of Claude Code's own; an MCP server's tools only as "mcp", since
    /// a server's name can say what you work on.
    static func tool(_ name: String?) -> LogValue {
        guard let name else { return LogValue("-") }
        if name.hasPrefix("mcp__") {
            return LogValue(AgentPlan.isWrapUp(name) ? "wrap_up" : name.contains("update_plan") ? "update_plan" : "mcp")
        }
        return LogValue(builtInTools.contains(name) ? name : "other")
    }

    private static let builtInTools: Set<String> = [
        "Bash", "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Glob", "Grep", "LS", "WebFetch",
        "WebSearch", "Task", "Agent", "TodoWrite", "AskUserQuestion", "ExitPlanMode", "EnterPlanMode",
        "BashOutput", "KillShell", "KillBash", "Monitor", "Skill", "SlashCommand", "ToolSearch",
    ]

    /// An error as its domain and code; its message can hold a path.
    static func error(_ error: Error) -> LogValue {
        let error = error as NSError
        return LogValue("\(error.domain.split(separator: ".").last ?? "?")#\(error.code)")
    }
}
