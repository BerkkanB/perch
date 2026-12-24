import AppKit
import SwiftUI

/// Runs the notch: two panels and the staged open/close animation.
///
/// - The **canvas** panel draws the notch. It has a fixed size and position centred on the
///   camera, so the shape always grows out of the centre and shrinks back into it. It lets
///   clicks through except while open.
/// - The **hot zone** panel is an invisible strip over the notch that notices the pointer and
///   clicks, so the canvas never blocks the menu bar.
@MainActor
final class NotchController {
    let model: NotchModel

    private let app: AppModel
    private var canvas: NotchPanel?
    private var canvasView: NotchCanvasView?
    private var hotZone: NotchPanel?
    private var shownPhase: NotchModel.Phase
    private var transition: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var exitWatcher: Timer?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?

    init(app: AppModel) {
        self.app = app
        // `rebuild` puts it on the right screen.
        let geometry = NSScreen.screens.first.map(NotchGeometry.init(screen:)) ?? NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            notchWidth: NotchGeometry.virtualWidth, notchHeight: 24, isVirtual: true
        )
        model = NotchModel(app: app, geometry: geometry)
        shownPhase = model.targetPhase
    }

    func start() {
        app.hud.canShow = { [weak model] in model?.canShow($0) ?? false }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        // For the notch not answering over full-screen apps: is it on the Space you moved to?
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lookForFullScreen()
                guard DebugLog.shared.isEnabled else { return }
                debugLog(.notch, "space changed", [
                    "full-screen app": .flag(Self.frontAppIsFullScreen),
                    "hot zone here": .flag(self.hotZone?.isOnActiveSpace ?? false), "hot zone visible": .flag(self.hotZone?.isVisible ?? false),
                    "notch here": .flag(self.canvas?.isOnActiveSpace ?? false),
                ])
            }
        }

        observeChanges { [weak self] in
            guard let self else { return }
            _ = app.prefs.notchEnabled
            // The panel is as big as the widest notch.
            _ = app.prefs.notchWing
            _ = app.prefs.notchScreen
            _ = app.prefs.notchHidesInFullScreen
            // Outside the tracking closure, so only the settings are observed here.
            DispatchQueue.main.async { self.rebuild() }
        }
        observeChanges { [weak self] in
            guard let self else { return }
            let isStandByShown = app.isStandByShown
            _ = model.isKeptOut
            DispatchQueue.main.async {
                self.canvas?.isKeptAway = isStandByShown
                self.hotZone?.isKeptAway = isStandByShown
                // The hot zone only belongs on a screen with a notch.
                if !isStandByShown { self.updateMouseHandling(for: self.shownPhase) }
            }
        }
        observeChanges { [weak self] in
            guard let self else { return }
            let target = model.targetPhase
            if target == .expanded { model.updateRequestingSession() }
            let takesText = target == .expanded && app.agents.pendingApproval != nil
            let badgeWidth = model.bodySize(for: .badge).width
            let hudWidth = model.bodySize(for: .hud).width
            let openHeight = model.bodySize(for: .expanded).height
            let light = model.light
            let idleHeight = model.bodySize(for: .idle).height
            let lightStyle = app.prefs.notchLight
            let busyAgents = app.agents.activeSessions.count
            let doneMessage = model.scene.message.flatMap { $0.isDone ? $0.id : nil }
            DispatchQueue.main.async {
                self.rotateGlance(busyAgents > 1)
                if target == .badge, target == self.shownPhase, badgeWidth != self.shownBadgeWidth {
                    self.resizeWings(from: self.shownBadgeWidth, to: badgeWidth, phase: .badge)
                }
                if target == .hud, target == self.shownPhase, hudWidth != self.shownHUDWidth {
                    self.resizeWings(from: self.shownHUDWidth, to: hudWidth, phase: .hud)
                }
                if target == .hud, let doneMessage, doneMessage != self.glowedMessage {
                    self.glowedMessage = doneMessage
                    self.glowWhenOut()
                }
                if target == .idle, target == self.shownPhase, idleHeight != self.shownIdleHeight {
                    // The light came or went under a virtual notch, which shows only with it.
                    self.canvasView?.setShape(height: idleHeight, spring: idleHeight > 0 ? Motion.wingsOut : Motion.wingsIn)
                    self.updateMouseHandling(for: .idle)
                }
                self.shownIdleHeight = idleHeight
                self.shownHUDWidth = hudWidth
                self.canvasView?.setLight(light, style: lightStyle, visible: target != .expanded)
                if openHeight != self.shownOpenHeight {
                    self.resizeOpen(from: self.shownOpenHeight, to: openHeight, staysOpen: target == .expanded)
                }
                self.canvas?.takesText = takesText
                self.shownBadgeWidth = badgeWidth
                self.shownOpenHeight = openHeight
                self.show(target)
            }
        }
    }

    private var glanceTimer: Timer?

    /// While several agents are busy, the collapsed notch shows each in turn.
    private func rotateGlance(_ on: Bool) {
        guard on != (glanceTimer != nil) else { return }
        glanceTimer?.invalidate()
        glanceTimer = nil
        guard on else { return }
        var turnStarted = Date.now
        let timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                // An agent with a longer text to scroll through keeps its turn for a few ticks.
                guard let self, Date.now.timeIntervalSince(turnStarted) + timer.tolerance >= self.model.glanceTurnDuration else { return }
                turnStarted = .now
                // Not in a SwiftUI animation: the badge cross-fades to the next agent in Core
                // Animation (see `AgentWings`).
                self.model.glanceRotation += 1
            }
        }
        timer.tolerance = 0.4
        glanceTimer = timer
    }

    private var shownBadgeWidth: CGFloat = 0
    private var shownHUDWidth: CGFloat = 0
    private var shownIdleHeight: CGFloat = 0
    /// The done message the glow last played for, so it plays once per message.
    private var glowedMessage: UUID?
    private var shownOpenHeight: CGFloat = 0
    private var canvasShrinkTask: Task<Void, Never>?

    /// Sessions came or went, or an approval appeared: the open list changed height. The panel
    /// grows at once and shrinks after the shape has, and an open notch springs to the new height.
    private func resizeOpen(from old: CGFloat, to new: CGFloat, staysOpen: Bool) {
        guard let canvas else { return }
        canvasShrinkTask?.cancel()
        let target = frame(for: model.canvasSize)
        if target.height >= canvas.frame.height {
            canvas.setFrame(target, display: true)
        } else {
            canvasShrinkTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, let canvas = self.canvas else { return }
                canvas.setFrame(self.frame(for: self.model.canvasSize), display: true)
            }
        }
        if shownPhase == .expanded, staysOpen, old > 0 {
            canvasView?.setShape(height: new, spring: new > old ? Motion.drop : Motion.lift)
        }
    }

    /// A timer started or stopped, the heat level changed, or a new HUD needs other room, while
    /// the wings are showing: widen or narrow both sides together.
    private func resizeWings(from old: CGFloat, to new: CGFloat, phase: NotchModel.Phase) {
        canvasView?.setShape(width: new, spring: new > old ? Motion.wingsOut : Motion.wingsIn)
        updateMouseHandling(for: phase)
    }

    /// A soft green glow around the island once the done message's wings are out.
    private func glowWhenOut() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, self.shownPhase == .hud else { return }
            self.canvasView?.glow(color: NSColor(Palette.good))
        }
    }

    /// The panel that draws the notch, for snapshots.
    var canvasWindow: NSWindow? { canvas }

    func expand() {
        guard canvas != nil, !model.isExpanded else { return }
        debugLog(.notch, "open")
        app.refreshAll()
        model.isExpanded = true
    }

    func collapse() {
        hoverTask?.cancel()
        model.isExpanded = false
        // It opens short again next time.
        if app.agents.showsAllSessions { app.agents.showsAllSessions = false }
    }

    // MARK: Animation

    /// Animates from what is on screen now to `target`. A new target cancels the steps still
    /// pending, and every spring starts from the current on-screen value, so reversing midway
    /// looks continuous.
    private func show(_ target: NotchModel.Phase) {
        guard target != shownPhase else { return }
        debugLog(.notch, "phase", [
            "from": .state(shownPhase), "to": .state(target), "session": .tag(model.scene.shown?.session.id),
            "shown as": .state(model.scene.shown?.state), "news": .state(app.hud.news?.rank), "setup": .flag(model.showsSetupBadge),
        ])
        shownPhase = target
        transition?.cancel()
        updateMouseHandling(for: target)

        transition = Task { [weak self] in
            await self?.animate(to: target)
        }
    }

    private func animate(to target: NotchModel.Phase) async {
        guard let shape = canvasView else { return }
        // Read when it's used: a virtual notch's idle size changes with the light, also during a pause.
        var size: CGSize { model.bodySize(for: target) }
        let radii = model.radii(for: target)
        let lineHeight = model.geometry.notchHeight
        let lineRadii = model.radii(for: .badge)

        func pause(_ milliseconds: Int) async -> Bool {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            return !Task.isCancelled
        }
        func showContent(_ phase: NotchModel.Phase?, _ animation: Animation) {
            withAnimation(animation) { model.contentPhase = phase }
        }

        if Motion.reduceMotion {
            // Cross-fades only: content out, resize at once, content back in.
            showContent(nil, Motion.reduced)
            guard await pause(200) else { return }
            shape.setShadow(visible: false)
            shape.setShape(width: size.width, height: size.height, topRadius: radii.top, bottomRadius: radii.bottom, spring: nil)
            if target == .expanded { shape.setShadow(visible: true) }
            guard target != .idle else { return }
            showContent(target, Motion.reduced)
            return
        }

        if target == .expanded {
            // 1. Stretch sideways from the camera, as a line.
            showContent(nil, Motion.contentOut)
            shape.setShape(
                width: size.width, height: lineHeight,
                topRadius: lineRadii.top, bottomRadius: lineRadii.bottom,
                spring: Motion.stretch
            )
            guard await pause(90) else { return }

            // 2. Drop down while the stretch is still settling.
            shape.setShape(height: size.height, topRadius: radii.top, bottomRadius: radii.bottom, spring: Motion.drop)
            guard await pause(120) else { return }

            // 3. The list fades in, then the shadow.
            showContent(.expanded, Motion.contentIn)
            guard await pause(200) else { return }
            shape.setShadow(visible: true)
            return
        }

        showContent(nil, Motion.contentOut)
        if shape.bodyHeight > lineHeight + 0.5 {
            // Closing: 1. once the list is fading, lift back up to a line.
            shape.setShadow(visible: false)
            guard await pause(60) else { return }
            shape.setShape(height: lineHeight, topRadius: lineRadii.top, bottomRadius: lineRadii.bottom, spring: Motion.lift)
            guard await pause(130) else { return }

            // 2. Pull into the centre.
            shape.setShape(
                width: size.width, height: size.height,
                topRadius: radii.top, bottomRadius: radii.bottom,
                spring: Motion.retract
            )
            guard target != .idle, await pause(150) else { return }
        } else {
            // Between the small states only the wings move. Shrinking, the content goes first, so
            // the wings never cut through text that is still fading.
            let growing = size.width > shape.bodyWidth
            if !growing, !Motion.reduceMotion {
                guard await pause(110) else { return }
            }
            shape.setShape(
                width: size.width, height: size.height,
                topRadius: radii.top, bottomRadius: radii.bottom,
                spring: growing ? Motion.wingsOut : Motion.wingsIn
            )
            guard target != .idle, await pause(growing ? 100 : 60) else { return }
        }
        showContent(target, Motion.contentIn)
    }

    /// Jumps straight to `phase`, without animation.
    private func snap(to phase: NotchModel.Phase) {
        let size = model.bodySize(for: phase)
        let radii = model.radii(for: phase)
        canvasView?.layoutSubtreeIfNeeded()
        canvasView?.cameraHeight = model.geometry.notchHeight
        canvasView?.setShape(
            width: size.width, height: size.height,
            topRadius: radii.top, bottomRadius: radii.bottom,
            spring: nil
        )
        canvasView?.setShadow(visible: phase == .expanded)
        canvasView?.setLight(model.light, style: app.prefs.notchLight, visible: phase != .expanded)
        model.contentPhase = phase
    }

    // MARK: Panels

    /// Pins the display, for screenshots and demos.
    var forcedScreen: NotchScreen?

    private var screenChoice: NotchScreen { forcedScreen ?? app.prefs.notchScreen }

    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        return screenChoice.index(
            in: screens.map(\.frame),
            builtIn: screens.firstIndex(where: \.isBuiltIn),
            pointer: NSEvent.mouseLocation,
            current: canvas == nil ? nil : model.geometry.screenFrame,
            // Open, or asking something, it stays where you're reading it.
            isHeld: shownPhase == .expanded || model.targetPhase == .expanded
        ).map { screens[$0] }
    }

    private var screenFollower: Timer?

    /// With several displays, checks a few times a second which one the pointer is on, and moves
    /// the notch there once it has stayed for a moment.
    private func followPointer(_ on: Bool) {
        guard on != (screenFollower != nil) else { return }
        screenFollower?.invalidate()
        screenFollower = nil
        guard on else { return }
        var candidate: CGRect?
        let timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let frame = self.targetScreen()?.frame, frame != self.model.geometry.screenFrame else {
                    candidate = nil
                    return
                }
                if candidate == frame {
                    candidate = nil
                    self.rebuild()
                } else {
                    candidate = frame
                }
            }
        }
        timer.tolerance = 0.1
        screenFollower = timer
    }

    private func rebuild() {
        followPointer(app.prefs.notchEnabled && screenChoice == .pointer && NSScreen.screens.count > 1)
        guard app.prefs.notchEnabled, let screen = targetScreen() else {
            canvas?.orderOut(nil)
            hotZone?.orderOut(nil)
            canvas = nil
            canvasView = nil
            hotZone = nil
            model.isExpanded = false
            return
        }

        transition?.cancel()
        hoverTask?.cancel()
        debugLog(.notch, "rebuilt", [
            "has notch": .flag(screen.safeAreaInsets.top > 0), "screens": .number(NSScreen.screens.count),
            "width": .points(screen.frame.width),
        ])
        model.geometry = NotchGeometry(screen: screen)
        lookForFullScreen()
        shownPhase = model.targetPhase

        if canvas == nil { canvas = makeCanvas() }
        if hotZone == nil { hotZone = makeHotZone() }
        canvas?.setFrame(frame(for: model.canvasSize), display: true)
        snap(to: shownPhase)
        updateMouseHandling(for: shownPhase)
        canvas?.orderFrontRegardless()
    }

    private func makeCanvas() -> NotchPanel {
        let panel = NotchPanel()
        panel.isKeptAway = app.isStandByShown
        let root = NotchRootView(model: model).environment(app)
        let hosting = FirstMouseHostingView(rootView: root)
        hosting.sizingOptions = []
        let view = NotchCanvasView(content: hosting)
        panel.contentView = view
        canvasView = view
        return panel
    }

    private func makeHotZone() -> NotchPanel {
        let panel = NotchPanel()
        panel.isKeptAway = app.isStandByShown
        // Explicitly accepting mouse events makes the fully transparent panel clickable.
        panel.ignoresMouseEvents = false
        let view = NotchHotZoneView(frame: .zero)
        view.onHoverChange = { [weak self] inside in self?.hoverChanged(inside) }
        view.onClick = { [weak self] offset in self?.clicked(at: offset) }
        panel.contentView = view
        return panel
    }

    private func updateMouseHandling(for phase: NotchModel.Phase) {
        let isOpen = phase == .expanded
        canvas?.ignoresMouseEvents = !isOpen

        if isOpen {
            startWatchingForExit()
        } else {
            stopWatchingForExit()
        }

        placeHotZone(for: phase)
        // Kept out of a full-screen app, it leaves the top edge to the menu bar that comes out there.
        if model.isKeptOut { hotZone?.orderOut(nil) } else { hotZone?.orderFrontRegardless() }
    }

    /// Going in and out of full screen changes the Space, so this is only looked up then and when
    /// the notch comes to another display.
    private func lookForFullScreen() {
        let isFullScreen = model.geometry.isVirtual && app.prefs.notchHidesInFullScreen
            && FullScreenSpace.isShown(on: model.geometry.screenFrame)
        if model.isOverFullScreen != isFullScreen { model.isOverFullScreen = isFullScreen }
    }

    /// The camera plus any wings beside it; never below the menu bar. Only the screen's top edge
    /// while a virtual notch is hidden and the pointer isn't on it.
    private func placeHotZone(for phase: NotchModel.Phase, isPointed: Bool = false) {
        let closed = phase == .expanded ? NotchModel.Phase.idle : phase
        let width = max(model.bodySize(for: closed).width, model.geometry.notchWidth)
        let height = model.isHidden && !isPointed ? Self.hiddenHotZoneHeight : model.geometry.notchHeight
        hotZone?.setFrame(frame(for: CGSize(width: width, height: height)), display: false)
    }

    private static let hiddenHotZoneHeight: CGFloat = 3

    private func frame(for size: CGSize) -> CGRect {
        let geometry = model.geometry
        return CGRect(
            x: geometry.midX - size.width / 2,
            y: geometry.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    // MARK: Click

    /// Opens the notch, or with a click on what an agent does or asks, right of the camera, that
    /// session in its app, without the notch opening on the way.
    private func clicked(at offset: CGFloat) {
        hoverTask?.cancel()
        let session = [.badge, .hud].contains(shownPhase) ? model.sessionShown(at: offset) : nil
        debugLog(.notch, "click", [
            "side": offset > 0 ? .word("right") : .word("left"), "offset": .points(offset), "phase": .state(shownPhase),
            "opens session": .tag(session?.id), "active space": .flag(hotZone?.isOnActiveSpace ?? false),
        ])
        guard let session else {
            expand()
            return
        }
        // The pointer is still on the notch, which must not open under it now.
        hoverIgnoredUntil = .now.addingTimeInterval(1.5)
        swell(false)
        app.openInApp(session)
    }

    /// Resting the pointer on the notch does nothing until then.
    private var hoverIgnoredUntil = Date.distantPast

    /// Whether the app in front fills the screen in its own Space, as Chrome or Slack in full screen
    /// do: no menu bar, for the debug log. Read from the window list, which needs no permission.
    private static var frontAppIsFullScreen: Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return windows.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return bounds["Y"] == 0 && bounds["Height"] == screen.frame.height && bounds["Width"] == screen.frame.width
        }
    }

    // MARK: Hover

    private func hoverChanged(_ inside: Bool) {
        hoverTask?.cancel()
        debugLog(.notch, "hover", [
            "inside": .flag(inside), "open": .flag(model.isExpanded), "ignored": .flag(Date.now < hoverIgnoredUntil),
            "active space": .flag(hotZone?.isOnActiveSpace ?? false), "full-screen app": .flag(Self.frontAppIsFullScreen),
        ])
        guard !model.isExpanded, Date.now >= hoverIgnoredUntil else { return }
        swell(inside)
        guard inside, app.prefs.notchExpandsOnHover else { return }
        // Opening waits for the hover-intent delay, so sweeping past the notch doesn't open it.
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: Motion.hoverIntent)
            guard !Task.isCancelled, let self else { return }
            guard let hotZone = self.hotZone, hotZone.frame.insetBy(dx: 0, dy: -1).contains(NSEvent.mouseLocation) else {
                self.swell(false)
                return
            }
            self.expand()
        }
    }

    /// Grows the closed notch slightly while the pointer is on it, so it responds at once even
    /// though opening waits for the hover-intent delay.
    private func swell(_ on: Bool) {
        if model.isHidden { placeHotZone(for: shownPhase, isPointed: on) }
        guard let shape = canvasView, shownPhase != .expanded, !Motion.reduceMotion else { return }
        let size = model.bodySize(for: shownPhase)
        let radii = model.radii(for: shownPhase)
        let notch = model.geometry
        shape.setShape(
            width: on ? max(size.width, notch.notchWidth) + 14 : size.width,
            height: on ? notch.notchHeight + 3 : size.height,
            topRadius: on ? max(radii.top, 5) : radii.top,
            bottomRadius: on ? max(radii.bottom, 11) : radii.bottom,
            spring: Motion.hoverSwell
        )
    }

    /// The open notch's rect on screen.
    private var openRect: CGRect {
        let size = model.bodySize(for: .expanded)
        let width = size.width + 2 * model.radii(for: .expanded).top
        return frame(for: CGSize(width: width, height: size.height))
    }

    /// While open, checks a few times a second whether the pointer has left, and closes after a
    /// moment outside. A timer is more dependable than tracking areas on a panel that switches
    /// between ignoring and accepting the mouse, and it only runs while the notch is open.
    private func startWatchingForExit() {
        guard exitWatcher == nil else { return }
        var outsideSince: Date?
        exitWatcher = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // An approval keeps the notch open until it's answered or put off.
                // So does typing in it, until you click elsewhere.
                if self.app.agents.openingApproval != nil || self.canvas?.isKeyWindow == true
                    || self.openRect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) {
                    outsideSince = nil
                } else if let since = outsideSince {
                    if Date().timeIntervalSince(since) > Motion.closeDelay { self.collapse() }
                } else {
                    outsideSince = Date()
                }
            }
        }
    }

    private func stopWatchingForExit() {
        exitWatcher?.invalidate()
        exitWatcher = nil
    }
}
