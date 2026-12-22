import Foundation

/// The question an agent ends its turn with, in the Claude app's next-step box: "Commit and push
/// with only the timeout added?" with a button or two. It comes with a call to the app's
/// `wrap_up` tool. Unlike a permission request nothing waits for the answer, which is simply your
/// next message, so it can only be given in the app.
struct TurnQuestion: Equatable {
    var question: String
    /// What the agent did, in a few sentences.
    var recap: String?
    /// The answers it suggests.
    var options: [String]

    /// Nil when the turn ends without a question.
    init?(wrapUp input: [String: Any]) {
        guard let ask = input["ask"] as? String, !ask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        question = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        recap = (input["recap"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        options = (input["actions"] as? [[String: Any]] ?? []).compactMap { action in
            if let label = action["label"] as? String, !label.isEmpty { return label }
            // The app's own buttons: "create_pr".
            return (action["action"] as? String).map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
        }
    }
}

/// What a session's transcript says about where it stands, for sessions found running: their
/// events came before Perch did.
struct TranscriptTail: Equatable {
    var question: TurnQuestion?
    var lastPrompt: String?

    /// A message Claude Code sends by itself, in a tag: a background task's end, a monitor's event,
    /// a reminder. Yours don't start with one.
    static func isFromClaudeCode(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^<[a-z][a-z0-9_-]*[ >]"#, options: .regularExpression) != nil
    }

    /// Every configuration folder's, for sessions run with another `CLAUDE_CONFIG_DIR` too.
    static var projects: [URL] { ClaudeConfigs.all().map { $0.appendingPathComponent("projects") } }

    /// Reads the end of the session's transcript, which can be very long. After hours of work or a
    /// few pictures your last prompt is megabytes back, so it reads further until it finds one, up
    /// to `most`.
    static func read(sessionID: String, in projects: [URL] = projects, bytes: UInt64 = 400_000, most: UInt64 = 8_000_000) -> TranscriptTail? {
        let folders = projects.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        let files = folders.map { $0.appendingPathComponent("\(sessionID).jsonl") }
        guard let file = files.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let handle = try? FileHandle(forReadingFrom: file),
              let size = try? handle.seekToEnd()
        else { return nil }
        defer { try? handle.close() }
        var length = min(bytes, size)
        while true {
            try? handle.seek(toOffset: size - length)
            guard let data = try? handle.read(upToCount: Int(length)) else { return nil }
            let tail = TranscriptTail(lines: data)
            let next = min(length * 4, most, size)
            if tail.lastPrompt != nil || next <= length { return tail }
            length = next
        }
    }

    init(lines data: Data) {
        for line in data.split(separator: UInt8(ascii: "\n")) {
            // The first line may be cut off; it isn't JSON then.
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  entry["isSidechain"] as? Bool != true,
                  let content = (entry["message"] as? [String: Any])?["content"]
            else { continue }
            let blocks = content as? [[String: Any]] ?? [["type": "text", "text": content]]

            switch entry["type"] as? String {
            case "assistant":
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let name = block["name"] as? String, AgentPlan.isWrapUp(name) else { continue }
                    question = TurnQuestion(wrapUp: block["input"] as? [String: Any] ?? [:])
                }
            case "user":
                guard let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String else { continue }
                // Any message moves the conversation on; only your own is a prompt to show.
                question = nil
                // Neither is the summary a long session goes on from.
                if entry["isMeta"] as? Bool != true, entry["isCompactSummary"] as? Bool != true, !Self.isFromClaudeCode(text) {
                    lastPrompt = ToolDescription.firstLine(text, limit: 300)
                }
            default:
                continue
            }
        }
    }
}
