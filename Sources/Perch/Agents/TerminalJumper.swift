import AppKit

/// Brings an agent's terminal (or editor) to the front.
///
/// Phase 1 activates the app the agent runs in, found from the environment its hook ran with.
/// Jumping to the exact tab or tmux pane comes later.
@MainActor
enum TerminalJumper {
    /// Opens the very session when it's in the Claude app, else brings its app to the front.
    static func jump(to session: AgentSession) {
        if let link = sessionLink(session) {
            NSWorkspace.shared.open(link)
        } else {
            jump(to: session.terminal)
        }
    }

    static func sessionLink(_ session: AgentSession) -> URL? {
        guard session.terminal?.bundleID == "com.anthropic.claudefordesktop", let id = session.appSessionID,
              id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
        else { return nil }
        return URL(string: "claude://code/continue?session=\(id)")
    }

    private static func jump(to terminal: TerminalInfo?) {
        guard let bundleID = terminal?.bundleID else { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
