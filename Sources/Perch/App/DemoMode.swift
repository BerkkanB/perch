import AppKit
import Carbon.HIToolbox

/// Debug-only launch flags for checking the real UI:
///   --demo-notch idle|badge|hud|expanded   pins the notch in that state
///   --demo-screen pointer|main|builtIn     pins the display the notch is on
///   --demo-menu                            opens the menu bar panel
///   --snapshot <dir>                       captures every window and state to PNGs, then quits
///   --setup-only                           with --snapshot, only the tour and the update messages
@MainActor
enum DemoMode {
    static func apply(
        arguments: [String],
        model: AppModel,
        notch: NotchController,
        statusItem: StatusItemController,
        settings: SettingsWindowController,
        standby: StandByController,
        tour: TourWindowController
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
        // Screenshots show the real notch, wherever the pointer is.
        notch.forcedScreen = value(after: "--demo-screen").flatMap(NotchScreen.init)
            ?? (arguments.contains("--snapshot") || arguments.contains("--test-fullscreen") ? .builtIn : nil)
        if arguments.contains("--demo-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { statusItem.showPanel() }
        }
        if let path = value(after: "--test-fullscreen") {
            Task {
                await FullScreenCheck.run(notch, reportTo: path)
                exit(0)
            }
        }
        // Takes the update that's really out, click included: for a throwaway copy built as an
        // older version (VERSION=0.0.1 ./scripts/build-app.sh).
        if arguments.contains("--test-update") {
            Task {
                while model.updates.stage != .ready { try? await Task.sleep(for: .milliseconds(200)) }
                model.updates.proceed()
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
                let snapshotter = Snapshotter(directory: directory)
                await snapshotter.captureSetup(model: model, notch: notch, statusItem: statusItem, settings: settings, standby: standby, tour: tour)
                if !arguments.contains("--setup-only") {
                    await snapshotter.run(model: model, notch: notch, statusItem: statusItem, settings: settings, standby: standby)
                }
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
    static func run(_ notch: NotchController, reportTo path: String) async {
        var lines: [String] = []
        func noteNotch(_ when: String) {
            lines.append("\(when): notch \(notch.model.targetPhase), kept out \(notch.model.isKeptOut), panels visible \(NSApp.windows.filter { $0 is NotchPanel && $0.isVisible }.count)")
        }
        try? await Task.sleep(for: .seconds(1.5))
        noteNotch("before")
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
        noteNotch("in full screen")
        let screen = notch.canvasWindow?.screen ?? NSScreen.main!
        // The middle of the notch, in the window server's top-left coordinates.
        let point = CGPoint(x: screen.frame.midX, y: NSScreen.screens[0].frame.maxY - screen.frame.maxY + 5)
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
        noteNotch("after")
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

    /// StandBy without Accessibility access, whatever this Mac has.
    func captureStandByWarning(model: AppModel, standby: StandByController) async {
        let allowed = model.inputBlockingAllowed
        model.inputBlockingAllowed = false
        standby.show(onScreen: false)
        await wait(1600)
        capture(standby.contentWindow, as: "standby-warning", background: nil)
        standby.hide(animated: false)
        model.inputBlockingAllowed = allowed
    }

    /// Every pane, tall enough to show all of it, in light and in dark. Off screen.
    private func captureSettings(_ settings: SettingsWindowController, prefix: String) async {
        settings.show(onScreen: false)
        settings.window?.setContentSize(NSSize(width: 760, height: 1000))
        // One with the window active, for a moment: controls are gray in one that isn't.
        settings.show(tab: .notch, onScreen: false)
        NSApp.activate(ignoringOtherApps: true)
        settings.window?.makeKey()
        await wait(600)
        capture(settings.window, as: "\(prefix)-active", background: nil)
        NSApp.deactivate()
        for dark in [false, true] {
            settings.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for tab in SettingsTab.allCases {
                settings.show(tab: tab, onScreen: false)
                await wait(450)
                let name = tab.title.lowercased().replacingOccurrences(of: " ", with: "-")
                capture(settings.window, as: "\(prefix)-\(name)\(dark ? "-dark" : "")", background: nil)
            }
        }
        settings.window?.close()
    }

    /// The welcome tour page by page, and a new version in the notch, the menu and Settings.
    func captureSetup(model: AppModel, notch: NotchController, statusItem: StatusItemController, settings: SettingsWindowController, standby: StandByController, tour: TourWindowController) async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        await wait(1200)
        model.characters.reload()
        for step in TourStep.allCases {
            tour.show(step: step, onScreen: false)
            await wait(900)
            capture(tour.window, as: "tour-\(step.rawValue)-\(step)", background: nil)
            if step == .display {
                await wait(2600)
                capture(tour.window, as: "tour-display-moved", background: nil)
            }
            if step == .notch { capture(notch.canvasWindow, as: "tour-notch-above", background: .desktop) }
        }
        tour.window?.close()
        await captureStandByWarning(model: model, standby: standby)

        model.updates.simulate(
            .init(version: "9.9.9", download: URL(string: UpdateChecker.releases)!, sha256: String(repeating: "0", count: 64)), stage: .ready
        )
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "update-badge", background: .menuBar)
        notch.model.forcedPhase = .expanded
        await wait(900)
        capture(notch.canvasWindow, as: "update-notch", background: .menuBar)
        notch.model.forcedPhase = nil
        statusItem.showPanel()
        await wait(700)
        capture(statusItem.panelWindow, as: "update-menu", background: .desktop)
        statusItem.closePanel()
        await captureSettings(settings, prefix: "setup-settings")
        model.updates.simulate(nil)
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
        // In the menu: the notch leaves these tiles out unless you turn them on.
        statusItem.showPanel()
        await wait(700)
        capture(statusItem.panelWindow, as: "menu-traffic", background: .desktop)
        statusItem.closePanel()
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

        // Coding agent sessions, from simulated hook events: a made-up team that flies satellites. The
        // README's pictures are some of these.
        let ghostty = ["__CFBundleIdentifier": "com.mitchellh.ghostty"]
        let terminal = ["__CFBundleIdentifier": "com.apple.Terminal"]
        let agents = model.agents
        // First, so the closed notch shows the one that starts last, at work.
        agents.simulate(["hook_event_name": "Stop", "session_id": "c", "cwd": "/code/ground-stations"], environment: ghostty)
        agents.simulate(["hook_event_name": "SessionStart", "session_id": "a", "cwd": "/code/satellite-beams"], environment: ghostty)
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the handover between two satellites"])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/satellite-beams/handover.py"]])
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "b", "cwd": "/code/starlink", "prompt": "get the next 60 satellites to their orbit"], environment: terminal)
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "b", "tool_name": "Bash", "tool_input": ["command": "make simulate"]])
        model.hud.dismiss()
        agents.simulateUsage(AgentUsage(
            fiveHour: .init(usedPercent: 11, resetsAt: .now.addingTimeInterval(4 * 3600 + 60)),
            sevenDay: .init(usedPercent: 2, resetsAt: .now.addingTimeInterval(6 * 3600 + 60))
        ))
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "glance-working", background: .menuBar)
        // Thinking: the dot grid steps while the agent has nothing to show yet.
        agents.simulate(["hook_event_name": "UserPromptSubmit", "session_id": "a", "prompt": "fix the handover between two satellites"])
        for index in 0..<6 {
            await wait(180)
            capture(notch.canvasWindow, as: "glance-thinking-\(index)", background: .menuBar)
        }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/satellite-beams/handover.py"]])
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
            "recap": "The flaky test waited on a fixed sleep; it now waits for the antenna to answer. All tests pass. Nothing is committed.",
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
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "c", "tool_name": "Read", "tool_input": ["file_path": "/code/ground-stations/antenna.py"]])
        for id in ["a", "b", "c"] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": id, "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
                "intro": "I'll find the failing test first, then fix the handover and run the whole suite.",
                "items": [["content": "Fix the beam switch", "status": "in_progress"], ["content": "Run the whole suite", "status": "pending"]],
            ]])
        }
        notch.model.forcedPhase = .badge
        await wait(1200)
        capture(notch.canvasWindow, as: "glance-plan-others", background: .menuBar)
        agents.simulate(["hook_event_name": "Stop", "session_id": "c"])

        // Only one busy agent, so its turn doesn't end: its plan scrolls, then its subagents run on.
        agents.simulate(["hook_event_name": "Stop", "session_id": "b"])
        for (name, intro) in [("long", "I'll find the failing test first, then fix the handover and run the whole suite."), ("short", "Fixing the handover.")] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
                "intro": intro,
                "items": [
                    ["content": "Find the failing test", "status": "completed"],
                    ["content": "Fix the beam switch", "status": "in_progress"],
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
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "agent_id": "x", "agent_type": "Explore", "tool_name": "Read", "tool_input": ["file_path": "/code/satellite-beams/antenna.py"]])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": ["items": [
            ["content": "Find the failing test", "status": "completed"],
            ["content": "Fix the beam switch", "status": "in_progress"],
            ["content": "Run the whole suite", "status": "pending"],
        ]]])
        agents.selectedSessionID = "claude:a"
        agents.simulate(
            title: "Fix the satellite handover",
            shells: [.init(task: "Telemetry stream", pid: 1, startedAt: .now.addingTimeInterval(-7400), ports: [3000], memory: 240_000_000)],
            in: "claude:a",
            leftovers: [.init(task: "orbit-viewer --live", pid: 2, startedAt: .now.addingTimeInterval(-90_000), ports: [3001], memory: 1_900_000_000)]
        )
        await wait(900)
        capture(notch.canvasWindow, as: "notch-details", background: .menuBar)
        agents.selectedSessionID = nil
        agents.simulate(shells: [], in: "claude:a")
        for id in ["x", "y"] { agents.simulate(["hook_event_name": "SubagentStop", "session_id": "a", "agent_id": id]) }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/satellite-beams/handover.py"]])
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "b", "tool_name": "Bash", "tool_input": ["command": "make simulate"]])
        await wait(900)
        capture(notch.canvasWindow, as: "notch-agents", background: .menuBar)

        agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "b", "tool_name": "Bash", "tool_input": [
            "command": "make simulate SATELLITES=60 ORBIT=550km &&\n  ./plan-burns --avoid-debris --out burns.json &&\n  git add burns.json && git commit -m \"Raise 60 satellites to 550 km\" &&\n  git push origin main",
            "description": "Simulate, plan the burns and push",
        ]])
        await wait(1500)
        capture(notch.canvasWindow, as: "notch-approval", background: .menuBar)
        notch.model.forcedPhase = .badge
        await wait(900)
        capture(notch.canvasWindow, as: "glance-waiting", background: .menuBar)
        // One finishes while the other asks: green for it, and "+1" and the other's light in orange.
        agents.simulate(["hook_event_name": "Stop", "session_id": "a"])
        for (name, phase) in [("message", NotchModel.Phase.hud), ("badge", .badge)] {
            notch.model.forcedPhase = phase
            await wait(1600)
            capture(notch.canvasWindow, as: "glance-done-others-\(name)", background: .menuBar)
        }
        model.hud.dismiss()
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Write", "tool_input": ["file_path": "/code/satellite-beams/handover.py"]])
        notch.model.forcedPhase = .expanded
        agents.decide("claude:b", allow: true)

        agents.simulate(["hook_event_name": "PermissionRequest", "session_id": "b", "tool_name": "AskUserQuestion", "tool_input": ["questions": [
            [
                "question": "Which orbit should the 60 new satellites go to?",
                "header": "Orbit",
                "multiSelect": false,
                "options": [
                    ["label": "550 km, 53°", "description": "Next to the ones already up there, so handovers stay short. Fills the gap over Europe."],
                    ["label": "570 km, 70°", "description": "Better coverage in the north, with fewer satellites overhead."],
                    ["label": "560 km, 97.6°", "description": "Over the poles, for ships and planes far from any ground station."],
                ],
            ],
            [
                "question": "What should the launch report cover?",
                "header": "Report",
                "multiSelect": true,
                "options": [
                    ["label": "Coverage", "description": "Speed and gaps, country by country"],
                    ["label": "Collision risk", "description": "Everything that passes within 5 km"],
                    ["label": "Fuel left", "description": ""],
                ],
            ],
            [
                "question": "When should the burns start?",
                "header": "Timing",
                "multiSelect": false,
                "options": [
                    ["label": "Now", "description": "The simulation passes."],
                    ["label": "Next orbit", "description": "In 95 minutes, with a ground station in view."],
                ],
            ],
        ]]])
        await wait(900)
        capture(notch.canvasWindow, as: "notch-question-first", background: .menuBar)
        if let approval = agents.pendingApproval?.approval {
            agents.changeDraft(of: approval) {
                $0.pick("550 km, 53°", for: approval.questions[0])
                $0.pick("Coverage", for: approval.questions[1])
                $0.pick("Collision risk", for: approval.questions[1])
                $0.page = 1
            }
        }
        await wait(600)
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
        for (id, type, task) in [("x", "Explore", "Find where handovers drop"), ("y", "Plan", "Plan the new beam map")] {
            agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "Agent", "tool_input": ["description": task, "subagent_type": type]])
            agents.simulate(["hook_event_name": "SubagentStart", "session_id": "a", "agent_id": id, "agent_type": type])
        }
        agents.simulate(["hook_event_name": "PreToolUse", "session_id": "a", "tool_name": "mcp__ccd_turn__update_plan", "tool_input": [
            "intro": "I'll find where handovers drop, plan the beam map, then fix the switch and run every test.",
            "items": [
                ["content": "Find the failing test", "status": "completed"],
                ["content": "Fix the beam switch", "status": "in_progress"],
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
        await captureSettings(settings, prefix: "settings")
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
