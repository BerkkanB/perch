import AppKit
import Carbon.HIToolbox

/// Debug-only launch flags for checking the real UI:
///   --demo-notch idle|badge|hud|expanded   pins the notch in that state
///   --demo-menu                            opens the menu bar panel
///   --snapshot <dir>                       captures every window and state to PNGs, then quits
@MainActor
enum DemoMode {
    static func apply(
        arguments: [String],
        model: AppModel,
        notch: NotchController,
        statusItem: StatusItemController,
        settings: SettingsWindowController,
        standby: StandByController
    ) {
        #if DEBUG
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        if let name = value(after: "--demo-notch"), let phase = phase(named: name) {
            if phase == .hud { showSampleHUD(model) }
            notch.model.forcedPhase = phase
        }
        if arguments.contains("--demo-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { statusItem.showPanel() }
        }
        if let path = value(after: "--test-fullscreen") {
            Task {
                await FullScreenCheck.run(reportTo: path)
                exit(0)
            }
        }
        if let path = value(after: "--test-standby") {
            Task {
                await StandByCheck.run(standby, reportTo: path)
                exit(0)
            }
        }
        if let directory = value(after: "--snapshot") {
            Task {
                await Snapshotter(directory: directory).run(model: model, notch: notch, statusItem: statusItem, settings: settings, standby: standby)
                exit(0)
            }
        }
        #endif
    }

    #if DEBUG
    static func phase(named name: String) -> NotchModel.Phase? {
        switch name {
        case "idle": .idle
        case "badge": .badge
        case "hud": .hud
        case "expanded": .expanded
        default: nil
        }
    }

    static func showSampleHUD(_ model: AppModel) {
        model.hud.show(HUDMessage(symbol: "sun.max.fill", title: "Stay Awake", value: "On · 1h", tint: Palette.stayAwake), for: 3600)
    }
    #endif
}

#if DEBUG
/// Puts a window in full screen, as Chrome or Slack would be, and writes down which windows are
/// under the notch, front to back, and whether the notch's own are on that Space.
@MainActor
private enum FullScreenCheck {
    static func run(reportTo path: String) async {
        var lines: [String] = []
        try? await Task.sleep(for: .seconds(1.5))
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.collectionBehavior = [.fullScreenPrimary]
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(0.5))
        window.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(3))
        lines.append("full screen: \(window.styleMask.contains(.fullScreen))")

        let pid = ProcessInfo.processInfo.processIdentifier
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
        // The middle of the notch, in the window server's top-left coordinates.
        let point = CGPoint(x: screen.frame.midX, y: 5)
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in onScreen {
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(point)
            else { continue }
            let mine = (info[kCGWindowOwnerPID as String] as? Int32) == pid
            lines.append("under the notch: \(info[kCGWindowOwnerName as String] ?? "?")\(mine ? " (Perch)" : "") layer \(info[kCGWindowLayer as String] ?? "?") \(Int(bounds["Width"] ?? 0))x\(Int(bounds["Height"] ?? 0))")
        }
        for panel in NSApp.windows where panel is NotchPanel {
            lines.append("notch panel: visible \(panel.isVisible) on this Space \(panel.isOnActiveSpace) ignores mouse \(panel.ignoresMouseEvents) level \(panel.level.rawValue) frame \(panel.frame)")
        }
        window.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(2))
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// Opens StandBy for real for a few seconds, tries to get other apps in front of it, and writes
/// down what macOS actually did: whether the kiosk options took, and who ended up in front.
@MainActor
private enum StandByCheck {
    static func run(_ standby: StandByController, reportTo path: String) async {
        var lines: [String] = []
        func note(_ line: String) { lines.append(line) }
        func front() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "none" }
        func applied() -> NSApplication.PresentationOptions { NSApp.currentSystemPresentationOptions }

        try? await Task.sleep(for: .seconds(1))
        let clock = ContinuousClock()
        let showTime = clock.measure { standby.show() }
        note("show() took \(showTime)")
        let kioskTime = clock.measure {
            let kiosk = Kiosk()
            kiosk.engage()
            kiosk.disengage()
        }
        note("a kiosk engage and disengage takes \(kioskTime)")
        // Main-thread hitches over the next 1.5 s, the length of the fade.
        var worst = Duration.zero
        var last = clock.now
        for _ in 0..<75 {
            try? await Task.sleep(for: .milliseconds(20))
            let now = clock.now
            worst = max(worst, now - last - .milliseconds(20))
            last = now
        }
        note("longest main-thread hitch while it fades in: \(worst)")
        try? await Task.sleep(for: .seconds(1.5))
        let options = applied()
        let pid = ProcessInfo.processInfo.processIdentifier
        let infos = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
        for info in infos {
            let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            note("window layer \(info[kCGWindowLayer as String] ?? "?") onscreen \(info[kCGWindowIsOnscreen as String] ?? false) alpha \(info[kCGWindowAlpha as String] ?? "?") size \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0)")
        }
        for window in NSApp.windows where window is StandByWindow {
            note("StandByWindow visible \(window.isVisible) alpha \(window.alphaValue) level \(window.level.rawValue) occlusion visible \(window.occlusionState.contains(.visible)) frame \(window.frame)")
        }
        note("front after opening: \(front()), Perch active: \(NSApp.isActive), policy regular: \(NSApp.activationPolicy() == .regular)")
        for (name, option) in [("hideDock", NSApplication.PresentationOptions.hideDock), ("hideMenuBar", .hideMenuBar),
                               ("disableProcessSwitching", .disableProcessSwitching), ("disableForceQuit", .disableForceQuit),
                               ("disableSessionTermination", .disableSessionTermination), ("disableAppleMenu", .disableAppleMenu)] {
            note("applied \(name): \(options.contains(option))")
        }
        for bundleID in ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal"] {
            guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { continue }
            other.activate()
            try? await Task.sleep(for: .milliseconds(150))
            let soon = front()
            try? await Task.sleep(for: .milliseconds(850))
            note("activated \(other.localizedName ?? bundleID): front 0.15 s later \(soon), 1 s later \(front()), kiosk applied: \(applied().contains(.disableProcessSwitching))")
        }
        // With Accessibility, a key never reaches macOS: post one as the keyboard would.
        note("Accessibility allowed: \(InputBlocker.isAllowed), tap running: \(standby.isBlockingInput), listen access: \(CGPreflightListenEventAccess()), post access: \(CGPreflightPostEventAccess())")
        if InputBlocker.isAllowed {
            let before = InputBlocker.stopped
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: down)?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(1200))
            note("keys stopped before macOS saw them: \(InputBlocker.stopped - before) of 2, seen \(InputBlocker.seen)"); InputBlocker.seen = []
            // Typing that asked for the password; put it away for the checks below.
            standby.cancelPasswordForCheck()
            try? await Task.sleep(for: .milliseconds(200))
        }

        // A key asks for the password, inside StandBy.
        standby.requestDismiss()
        try? await Task.sleep(for: .milliseconds(600))
        let field = NSApp.keyWindow?.firstResponder
        note("password asked: key window StandBy \(NSApp.keyWindow is StandByWindow), typing goes to \(field.map { String(describing: type(of: $0)) } ?? "nothing")")
        for window in NSApp.windows where window is StandByWindow {
            note("while asking: level \(window.level.rawValue) on screen \(window.occlusionState.contains(.visible)) front \(front()) kiosk \(applied().contains(.disableProcessSwitching))")
        }
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            finder.activate()
            try? await Task.sleep(for: .seconds(1))
            note("activated Finder while asking: front \(front()), kiosk \(applied().contains(.disableProcessSwitching))")
        }
        if InputBlocker.isAllowed {
            let before = InputBlocker.stopped
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(1200))
            note("⌘Space while the password field shows, stopped: \(InputBlocker.stopped - before) of 2, seen \(InputBlocker.seen)")
        }
        note("a wrong password is \(StandByController.isPassword("definitely-not-it-\(UUID())", of: NSUserName()) ? "ACCEPTED" : "refused")")

        // A new app opening, which comes to the front by itself.
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").isEmpty
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"),
           let launched = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) {
            try? await Task.sleep(for: .milliseconds(300))
            let soon = front()
            try? await Task.sleep(for: .milliseconds(1200))
            note("opened TextEdit: front 0.3 s later \(soon), 1.5 s later \(front()), kiosk applied: \(applied().contains(.disableProcessSwitching))")
            if !wasRunning { launched.terminate() }
        }
        standby.hide(animated: false)
        try? await Task.sleep(for: .milliseconds(300))
        note("after closing: policy regular: \(NSApp.activationPolicy() == .regular), options left: \(applied().rawValue)")
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// Captures Perch's own windows (no Screen Recording permission needed for your own windows).
@MainActor
private struct Snapshotter {
    let directory: String

    private typealias CaptureFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// characters.html: every character playing enlarged and at its real size, then frame by
    /// frame, from the same pictures and timings the app uses.
    private func captureCharacters() {
        let sections = AgentCharacter.all.map { character -> String in
            let frames = character.frames.compactMap { frame -> String? in
                guard let image = character.image(of: frame),
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
                let milliseconds = Int((frame.duration * 1000).rounded())
                return "<figure><img src=\"data:image/png;base64,\(png.base64EncodedString())\" data-ms=\"\(milliseconds)\"><figcaption>\(milliseconds) ms</figcaption></figure>"
            }
            return """
            <section><h2>\(String(describing: character).replacingOccurrences(of: "Perch.AgentSession.State.", with: ""))</h2>
            <div class="row"><img class="play big"><img class="play real"><div class="frames">\(frames.joined())</div></div></section>
            """
        }
        let page = """
        <!doctype html><meta charset="utf-8"><title>Perch characters</title>
        <style>
        body { background: #000; color: #999; font: 13px -apple-system, sans-serif; margin: 24px }
        h2 { color: #fff; font-size: 15px; margin: 18px 0 8px }
        img { image-rendering: pixelated }
        .row { display: flex; align-items: center; gap: 24px }
        .big { width: 192px; height: 168px; background: #111; flex: none }
        .real { width: 24px; height: 21px; flex: none }
        .frames { display: flex; flex-wrap: wrap; gap: 8px }
        .frames img { width: 96px; height: 84px; background: #111 }
        figure { margin: 0; text-align: center }
        </style>
        \(sections.joined(separator: "\n"))
        <script>
        for (const section of document.querySelectorAll("section")) {
          const frames = [...section.querySelectorAll("figure img")], players = section.querySelectorAll(".play")
          let index = -1
          const next = () => {
            index = (index + 1) % frames.length
            for (const player of players) player.src = frames[index].src
            setTimeout(next, +frames[index].dataset.ms)
          }
          next()
        }
        </script>
        """
        try? page.write(to: URL(fileURLWithPath: directory).appendingPathComponent("characters.html"), atomically: true, encoding: .utf8)
    }

    func run(model: AppModel, notch: NotchController, statusItem: StatusItemController, settings: SettingsWindowController, standby: StandByController) async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        await wait(1200)

        // Notch states.
        for name in ["idle", "badge", "hud", "expanded"] {
            if name == "hud" { DemoMode.showSampleHUD(model) }
            notch.model.forcedPhase = DemoMode.phase(named: name)
            await wait(900)
            capture(notch.canvasWindow, as: "notch-\(name)", background: .menuBar)
        }

        // An agent finishing: the tick pops in, draws itself and rings out, then "done" follows.
        notch.model.forcedPhase = .idle
        await wait(900)
        model.hud.show(.done("macos-sleep-cancel", after: 11), for: 3600)
        notch.model.forcedPhase = .hud
        await wait(120)
        for index in 0..<10 {
            capture(notch.canvasWindow, as: "done-\(index)", background: .menuBar)
            await wait(90)
        }
        await wait(900)
        capture(notch.canvasWindow, as: "notch-done", background: .menuBar)
        notch.model.forcedPhase = .idle
        for index in 0..<4 {
            await wait(60)
            capture(notch.canvasWindow, as: "done-out-\(index)", background: .menuBar)
        }
        model.hud.dismiss()
        notch.model.forcedPhase = .expanded
        await wait(900)

        // A secondary module switched on, to check the "on" styling.
        if let other = model.secondary.first {
            await other.setOn(true, source: .ui)
            await wait(500)
            capture(notch.canvasWindow, as: "notch-expanded-both-on", background: .menuBar)
            await other.setOn(false, source: .ui)
        }

        // The badge with a timer and with the heat warning, without running pmset.
        notch.model.forcedPhase = .badge
        model.stayAwake.setPreviewState(isOn: true)
        for (name, timer, hot) in [("plain", false, false), ("timer", true, false), ("hot", false, true), ("timer-hot", true, true)] {
            if timer { model.stayAwake.autoOff.start(duration: 72 * 60) } else { model.stayAwake.autoOff.cancel() }
            model.power.setPreviewThermalState(hot ? .serious : .nominal)
            await wait(700)
            capture(notch.canvasWindow, as: "badge-\(name)", background: .menuBar)
        }
        model.stayAwake.autoOff.cancel()
        model.power.update()
        notch.model.forcedPhase = .expanded

        // Stay Awake shown as on for an hour, without running pmset.
        model.stayAwake.setPreviewState(isOn: true)
        model.stayAwake.autoOff.start(duration: 60 * 60)
        await wait(500)
        capture(notch.canvasWindow, as: "notch-expanded-awake", background: .menuBar)

        // The countdown part way through, in its last minute, and with no time limit.
        for (name, remaining, total) in [("half", 12.0 * 60 + 34, 30.0 * 60), ("last-minute", 42.0, 15.0 * 60)] {
            model.stayAwake.autoOff.setPreview(remaining: remaining, of: total)
            await wait(1300)
            capture(notch.canvasWindow, as: "notch-expanded-awake-\(name)", background: .menuBar)
        }
        model.stayAwake.autoOff.cancel()
        await wait(1300)
        capture(notch.canvasWindow, as: "notch-expanded-awake-infinite", background: .menuBar)
        model.stayAwake.setPreviewState(isOn: false)

        // Storage and memory running low, to check the warning colors.
        let gigabyte = ByteFormat.gigabyte, gibibyte = ByteFormat.gibibyte
        model.system.setPreview(
            storage: StorageReading(total: 494 * gigabyte, available: 8 * gigabyte),
            memory: MemoryReading(total: 16 * gibibyte, used: 14 * gibibyte + gibibyte / 2, swapUsed: 3 * gibibyte, pressure: .warning),
            dataUsage: DataUsageReading(received: 3_240_000_000, sent: 412_000_000)
        )
        await wait(500)
        capture(notch.canvasWindow, as: "notch-expanded-low-storage", background: .menuBar)

        // Today's apps under the Network tile.
        let today = Calendar.current.startOfDay(for: .now)
        let apps = [
            AppUsage(id: "com.brave.Browser", name: "Brave Browser", path: "/Applications/Brave Browser.app", received: 2_410_000_000, sent: 96_000_000),
            AppUsage(id: "com.tinyspeck.slackmacgap", name: "Slack", path: "/Applications/Slack.app", received: 312_000_000, sent: 41_000_000),
            AppUsage(id: "process:claude", name: "claude", received: 88_000_000, sent: 164_000_000),
            AppUsage(id: "process:mDNSResponder", name: "DNS (macOS)", received: 61_000_000, sent: 9_000_000),
            AppUsage(id: "com.apple.Music", name: "Music", path: "/System/Applications/Music.app", received: 48_000_000, sent: 1_200_000),
            AppUsage(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app", received: 12_000_000, sent: 3_000_000),
        ]
        model.traffic.setPreview(
            TrafficLog(previewDays: [DayTraffic(day: today, received: 3_240_000_000, sent: 412_000_000, apps: Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) }))]),
            showsApps: true
        )
        await wait(500)
        capture(notch.canvasWindow, as: "notch-expanded-traffic", background: .menuBar)
        model.traffic.showsApps = false
        model.system.start()

        // The opening and closing motion, frame by frame.
        notch.model.forcedPhase = .badge
        await wait(900)
        notch.model.forcedPhase = .expanded
        for frame in 0..<10 {
            await wait(35)
            capture(notch.canvasWindow, as: "open-\(frame)", background: .menuBar)
        }
        await wait(600)
        notch.model.forcedPhase = .badge
        for frame in 0..<10 {
            await wait(35)
            capture(notch.canvasWindow, as: "close-\(frame)", background: .menuBar)
        }
        notch.model.forcedPhase = nil
        model.hud.dismiss()

        captureCharacters()

        // Coding agent sessions, from simulated hook events.
        let ghostty = ["__CFBundleIdentifier": "com.mitchellh.ghostty"]
        let terminal = ["__CFBundleIdentifier": "com.apple.Terminal"]
        let agents = model.agents
        agents.simulate(["hook_event_name": "SessionStart", "session_id": "a", "cwd": "/code/auth-service"], environment: ghostty)
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the auth bug in middleware"])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/auth-service/middleware.ts"]])
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "b", "cwd": "/code/backend", "prompt": "run the server and watch logs"], environment: terminal)
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "b", "tool_name": "Bash", "tool_input": ["command": "npm run dev"]])
        agents.simulate(["hook_event_name": "Stop", "session_id": "c", "cwd": "/code/queries"], environment: ghostty)
        agents.simulateUsage(AgentUsage(
            fiveHour: .init(usedPercent: 11, resetsAt: .now.addingTimeInterval(4 * 3600 + 60)),
            sevenDay: .init(usedPercent: 2, resetsAt: .now.addingTimeInterval(6 * 3600 + 60))
        ))
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "glance-working", background: .menuBar)
        // Thinking: the dot grid steps while the agent has nothing to show yet.
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the auth bug in middleware"])
        for index in 0..<6 {
            await wait(180)
            capture(notch.canvasWindow, as: "glance-thinking-\(index)", background: .menuBar)
        }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/auth-service/middleware.ts"]])
        // More sessions than fit, folded and all.
        notch.model.forcedPhase = .expanded
        for index in 0..<5 { agents.simulate(["hook_event_name": "Stop", "session_id": "m\(index)", "cwd": "/code/project-\(index)"]) }
        model.hud.dismiss()
        for showsAll in [false, true] {
            agents.showsAllSessions = showsAll
            await wait(900)
            capture(notch.canvasWindow, as: "notch-sessions-\(showsAll ? "all" : "folded")", background: .menuBar)
        }
        agents.showsAllSessions = false
        for index in 0..<5 { agents.dismiss("claude:m\(index)") }

        // A turn that ended with a question.
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "c", "tool_name": "mcp__ccd_turn__wrap_up", "tool_input": [
            "recap": "The flaky test waited on a fixed sleep; it now waits for the server to be ready. All tests pass. Nothing is committed.",
            "ask": "Commit and push the fix?",
            "actions": [["label": "Yes, push"], ["label": "Not now"]],
        ]])
        agents.simulate(["hook_event_name": "Stop", "session_id": "c"])
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "glance-turn-question", background: .menuBar)
        notch.model.forcedPhase = .expanded
        await wait(900)
        capture(notch.canvasWindow, as: "notch-turn-question", background: .menuBar)
        agents.dismissQuestion(of: "claude:c")

        // With other busy agents, "+N" has room of its own.
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "c", "tool_name": "Read", "tool_input": ["file_path": "/code/queries/a.sql"]])
        for id in ["a", "b", "c"] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
                "intro": "I'll find the failing test first, then fix the middleware and run the whole suite.",
                "items": [["content": "Fix the token check", "status": "in_progress"], ["content": "Run the whole suite", "status": "pending"]],
            ]])
        }
        notch.model.forcedPhase = .badge
        await wait(1200)
        capture(notch.canvasWindow, as: "glance-plan-others", background: .menuBar)
        agents.simulate(["hook_event_name": "Stop", "session_id": "c"])

        // Only one busy agent, so its turn doesn't end: its plan scrolls, then its subagents run on.
        agents.simulate(["hook_event_name": "Stop", "session_id": "b"])
        for (name, intro) in [("long", "I'll find the failing test first, then fix the middleware and run the whole suite."), ("short", "Fixing the middleware.")] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
                "intro": intro,
                "items": [
                    ["content": "Find the failing test", "status": "completed"],
                    ["content": "Fix the token check", "status": "in_progress"],
                    ["content": "Run the whole suite", "status": "pending"],
                ],
            ]])
            notch.model.forcedPhase = .badge
            for index in 0..<4 {
                await wait(1200)
                capture(notch.canvasWindow, as: "glance-plan-\(name)-\(index)", background: .menuBar)
            }
        }
        // The next step takes the place of the one before.
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": ["advance": true]])
        for index in 0..<6 {
            await wait(40)
            capture(notch.canvasWindow, as: "text-change-\(index)", background: .menuBar)
        }
        agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": "x", "agent_type": "Explore"])
        agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": "y", "agent_type": "Plan"])
        agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        model.hud.dismiss()
        await wait(900)
        capture(notch.canvasWindow, as: "glance-background", background: .menuBar)
        notch.model.forcedPhase = .expanded
        await wait(900)
        capture(notch.canvasWindow, as: "notch-background", background: .menuBar)
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "agent_id": "x", "agent_type": "Explore", "tool_name": "Read", "tool_input": ["file_path": "/code/auth-service/token.ts"]])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": ["items": [
            ["content": "Find the failing test", "status": "completed"],
            ["content": "Fix the token check", "status": "in_progress"],
            ["content": "Run the whole suite", "status": "pending"],
        ]]])
        agents.selectedSessionID = "claude:a"
        agents.simulate(
            title: "Fix the login bug",
            shells: [.init(task: "Dev server", pid: 1, startedAt: .now.addingTimeInterval(-7400), ports: [3000], memory: 240_000_000)],
            in: "claude:a",
            leftovers: [.init(task: "next dev --turbo", pid: 2, startedAt: .now.addingTimeInterval(-90_000), ports: [3001], memory: 1_900_000_000)]
        )
        await wait(900)
        capture(notch.canvasWindow, as: "notch-details", background: .menuBar)
        agents.selectedSessionID = nil
        agents.simulate(shells: [], in: "claude:a")
        for id in ["x", "y"] { agents.simulate(["hook_event_name": "SubagentStop", "session_id": "a", "agent_id": id]) }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/auth-service/middleware.ts"]])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "b", "tool_name": "Bash", "tool_input": ["command": "npm run dev"]])
        await wait(900)
        capture(notch.canvasWindow, as: "notch-agents", background: .menuBar)

        agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "b", "tool_name": "Bash", "tool_input": [
            "command": "npm install lodash --save &&\n  npm run build -- --mode production &&\n  git add -A && git commit -m \"Add lodash and rebuild the production bundle\" &&\n  git push origin main",
            "description": "Install lodash, rebuild and push",
        ]])
        await wait(1500)
        capture(notch.canvasWindow, as: "notch-approval", background: .menuBar)
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "glance-waiting", background: .menuBar)
        notch.model.forcedPhase = .expanded

        agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "b", "tool_name": "AskUserQuestion", "tool_input": ["questions": [
            [
                "question": "Which version bump should I use for this release?",
                "header": "Version",
                "multiSelect": false,
                "options": [
                    ["label": "Minor (1.4.0)", "description": "New features: the agents panel and StandBy. Nothing that worked before breaks."],
                    ["label": "Patch (1.3.1)", "description": "Only if you'd rather ship the fixes now and the features later."],
                    ["label": "Major (2.0.0)", "description": "Signals a big change, though nothing is incompatible."],
                ],
            ],
            [
                "question": "What should the release notes cover?",
                "header": "Notes",
                "multiSelect": true,
                "options": [
                    ["label": "New features", "description": "Agents in the notch, StandBy, Sleep Now"],
                    ["label": "Fixes", "description": "Session order, long approvals"],
                    ["label": "Known issues", "description": ""],
                ],
            ],
        ]]])
        await wait(900)
        capture(notch.canvasWindow, as: "notch-question", background: .menuBar)

        // Menu bar panel.
        statusItem.showPanel()
        await wait(700)
        capture(statusItem.panelWindow, as: "menu", background: .desktop)
        statusItem.closePanel()

        // The menu bar panel with a timer running. Set after opening, which re-reads pmset.
        await wait(400) // the close animation
        statusItem.showPanel()
        // Twice: the refresh that opening starts can land after the first.
        for _ in 0..<2 {
            await wait(1000)
            model.stayAwake.setPreviewState(isOn: true)
            model.stayAwake.autoOff.setPreview(remaining: 18 * 60 + 5, of: 30 * 60)
        }
        await wait(1000)
        capture(statusItem.panelWindow, as: "menu-awake", background: .desktop)
        statusItem.closePanel()
        model.stayAwake.autoOff.cancel()
        model.stayAwake.setPreviewState(isOn: false)

        // StandBy, built off screen so the snapshot doesn't take over the Mac.
        standby.show(onScreen: false)
        for (index, delay) in [0, 150, 150, 150, 150, 200, 300].enumerated() {
            await wait(delay)
            capture(standby.contentWindow, as: "standby-open-\(index)", background: nil)
        }
        await wait(800)
        capture(standby.contentWindow, as: "standby", background: nil)
        agents.dismiss("claude:b")
        for (id, type, task) in [("x", "Explore", "Find where tokens expire"), ("y", "Plan", "Plan the migration")] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Agent", "tool_input": ["description": task, "subagent_type": type]])
            agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": id, "agent_type": type])
        }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
            "intro": "I'll find where tokens expire, plan the migration, then fix the check and run every test.",
            "items": [
                ["content": "Find the failing test", "status": "completed"],
                ["content": "Fix the token check", "status": "in_progress"],
                ["content": "Run the whole suite", "status": "pending"],
            ],
        ]])
        await wait(900)
        capture(standby.contentWindow, as: "standby-agents", background: nil)
        let standbyWindow = standby.contentWindow
        standby.hide()
        for index in 0..<4 {
            await wait(80)
            capture(standbyWindow, as: "standby-close-\(index)", background: nil)
        }
        await wait(600)
        for id in ["claude:a", "claude:b", "claude:c"] { agents.dismiss(id) }

        // Settings tabs.
        for tab in SettingsTab.allCases {
            settings.show(tab: tab)
            await wait(700)
            capture(settings.window, as: "settings-\(tab.title.lowercased().replacingOccurrences(of: " ", with: "-"))", background: nil)
        }
        settings.window?.close()
        print("Snapshots written to \(directory)")
    }

    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    enum Background { case menuBar, desktop }

    private func capture(_ window: NSWindow?, as name: String, background: Background?) {
        guard let window,
              let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")
        else { return }
        let create = unsafeBitCast(symbol, to: CaptureFunction.self)
        // Only this window, without its frame shadow, at full resolution.
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() else { return }

        let size = NSSize(width: image.width, height: image.height)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: image.width, pixelsHigh: image.height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        switch background {
        case .menuBar:
            NSColor(calibratedRed: 0.62, green: 0.66, blue: 0.80, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor(white: 1, alpha: 0.3).setFill()
            NSRect(x: 0, y: size.height - 64, width: size.width, height: 64).fill() // 32 pt menu bar at 2x
        case .desktop:
            NSGradient(starting: NSColor(calibratedRed: 0.42, green: 0.50, blue: 0.72, alpha: 1),
                       ending: NSColor(calibratedRed: 0.78, green: 0.62, blue: 0.70, alpha: 1))?
                .draw(in: NSRect(origin: .zero, size: size), angle: -45)
        case nil:
            break
        }
        context.cgContext.draw(image, in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()

        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: "\(directory)/\(name).png"))
    }
}
#endif
