import AppKit
import CoreGraphics
import IOKit.pwr_mgt
import LocalAuthentication
import SwiftUI

/// StandBy: a full-screen status screen (clock, agents, Stay Awake, battery), like StandBy on
/// iPhone. It opens from a shortcut, the menu, or after the Mac has been idle for a while.
///
/// While it shows, it keeps the display on, so the screen saver and macOS's own lock don't start.
/// It is a privacy screen, not a real lock: with "Ask for Touch ID" on (the default) closing it
/// needs Touch ID (a touch of the sensor, with nothing to click first) or the password, and app
/// switching is blocked meanwhile, but force-quitting Perch gets past it. So after a while (10 minutes by default) it hands over to the real lock by
/// turning the display off, and it closes itself whenever macOS locks or the Mac sleeps, so you
/// never have to unlock twice.
@MainActor
final class StandByController {
    private let app: AppModel
    private var windows: [StandByWindow] = []
    private var keyMonitor: Any?
    private var idleTimer: Timer?
    private var assertionID = IOPMAssertionID(0)
    private var isAuthenticating = false
    private var authContext: LAContext?
    private var touchTask: Task<Void, Never>?
    /// The app you were in when StandBy opened, which gets the keyboard back.
    private var appBefore: NSRunningApplication?
    private var handoverTask: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The content's entrance and exit, new for each time StandBy opens.
    private var presentation = StandByPresentation()
    private(set) var isShown = false

    init(app: AppModel) {
        self.app = app
    }

    func start() {
        observeChanges { [weak self] in
            guard let self else { return }
            let minutes = app.prefs.standbyIdleMinutes
            DispatchQueue.main.async { self.watchIdle(minutes: minutes) }
        }

        // macOS's own lock (or sleep) replaces StandBy, so you only unlock once. Nobody sees it
        // close then, so it goes at once.
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(animated: false) }
        }))
        observers.append((.default, NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(animated: false) }
        }))
    }

    // MARK: Showing

    /// The screen fades to black and the content settles in; slower when the Mac was idle, like
    /// the display dimming. `onScreen: false` builds the windows far off screen without taking
    /// over the Mac, for snapshots.
    func show(onScreen: Bool = true, fromIdle: Bool = false) {
        guard !isShown else { return }
        isShown = true
        let requiresAuth = app.prefs.standbyRequiresAuth
        let presentation = StandByPresentation()
        presentation.delay = fromIdle ? 0.6 : 0.15
        self.presentation = presentation

        windows = makeWindows(requiresAuth: requiresAuth)
        for window in windows {
            if !onScreen {
                window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            }
            window.alphaValue = 0
            window.orderFrontRegardless()
        }

        // Once the content has been drawn in its starting state, it can animate in.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, self.isShown, self.presentation === presentation else { return }
            presentation.phase = .shown
        }

        guard onScreen else {
            windows.forEach { $0.alphaValue = 1 }
            return
        }

        app.closeTransientUI()
        app.isStandByShown = true
        appBefore = NSWorkspace.shared.frontmostApplication
        takeFocus()
        NSApp.presentationOptions = requiresAuth
            ? [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication, .disableAppleMenu]
            : [.hideDock, .hideMenuBar]
        NSCursor.setHiddenUntilMouseMoves(true)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduceMotion ? 0.2 : fromIdle ? Motion.standbyIdleFadeIn : Motion.standbyFadeIn
            context.timingFunction = CAMediaTimingFunction(name: fromIdle ? .easeInEaseOut : .easeOut)
            windows.forEach { $0.animator().alphaValue = 1 }
        }

        // Keep the display (and so the screen saver and auto-lock) from kicking in underneath.
        IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Perch StandBy" as CFString,
            &assertionID
        )

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestDismiss() }
            return nil
        }

        scheduleHandover(after: app.prefs.standbyLockAfterMinutes)
        if requiresAuth { listenForTouch() }
    }

    // MARK: Screens

    /// One window per screen, each with the whole of StandBy. The sensor listens through the
    /// window that gets the keyboard.
    private func makeWindows(requiresAuth: Bool) -> [StandByWindow] {
        let main = Self.contentScreen
        return NSScreen.screens.map { screen in
            let window = StandByWindow(screen: screen)
            let view = StandByView(
                presentation: presentation,
                listensForTouch: screen == main,
                requiresAuth: requiresAuth,
                onDismiss: { [weak self] in self?.requestDismiss() }
            )
            .environment(app)
            window.contentView = NSHostingView(rootView: view)
            return window
        }
    }

    /// A monitor was connected, removed or rearranged while StandBy shows: cover them all anew.
    private func screensChanged() {
        guard isShown else { return }
        let old = windows
        windows = makeWindows(requiresAuth: app.prefs.standbyRequiresAuth)
        for window in windows {
            if isAuthenticating { window.level = .normal }
            window.orderFrontRegardless()
        }
        old.forEach { $0.orderOut(nil) }
        // The sensor's view went with its window; `listenForTouch` starts over.
        presentation.touchID?.invalidate()
        presentation.touchID = nil
        if !isAuthenticating { takeFocus() }
    }

    // MARK: Touch ID without a dialog

    /// Makes Perch the active app with StandBy's window key. Plain `activate()` only asks, and
    /// macOS says no when StandBy opens from the notch (which never takes focus) or by itself.
    private func takeFocus() {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if let window = contentWindow, !window.isKeyWindow { window.makeKey() }
    }

    /// The sensor only listens for an active app whose key window is in view.
    private var canListenForTouch: Bool {
        guard let window = contentWindow else { return false }
        return NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible)
    }

    /// Waits for a touch of the sensor for as long as StandBy shows, through the system's Touch ID
    /// view (kept invisible) instead of its dialog, and takes focus back when something else gets
    /// it. Without Touch ID, or while it's locked after too many wrong fingers, a click or key
    /// asks for the password.
    private func listenForTouch() {
        touchTask?.cancel()
        touchTask = Task { [weak self] in
            var quickFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, self.isShown, !self.isAuthenticating else { return }
                guard self.canListenForTouch else {
                    // It stopped listening when it lost focus; start afresh once it's back.
                    self.presentation.touchID?.invalidate()
                    self.presentation.touchID = nil
                    self.takeFocus()
                    continue
                }
                // Don't keep at it when it fails every time at once.
                guard self.presentation.touchID == nil, quickFailures < 5 else { continue }

                let context = LAContext()
                guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
                    quickFailures += 1
                    continue
                }
                self.presentation.touchID = context
                // The view has to be in the window first: it's what keeps the dialog away.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                let started = Date.now
                context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "close StandBy") { touched, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isShown, self.presentation.touchID === context else { return }
                        self.presentation.touchID = nil
                        if touched { self.hide() } else { quickFailures = Date.now.timeIntervalSince(started) > 5 ? 0 : quickFailures + 1 }
                    }
                }
            }
        }
    }

    private func stopListeningForTouch() {
        touchTask?.cancel()
        touchTask = nil
        presentation.touchID?.invalidate()
        presentation.touchID = nil
    }

    /// After `minutes`, lets the display turn off so macOS's real lock takes over; StandBy closes
    /// when the lock notification arrives. If macOS doesn't ask for a password, StandBy stays.
    private func scheduleHandover(after minutes: Int) {
        handoverTask?.cancel()
        guard minutes > 0 else { return }
        handoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, let self, self.isShown else { return }
            self.releaseDisplayAssertion()
            _ = await Shell.run("/usr/bin/pmset", ["displaysleepnow"])
        }
    }

    private func releaseDisplayAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    /// A click or key press: close, after Touch ID or the password when that's turned on.
    func requestDismiss() {
        guard isShown, !isAuthenticating else { return }
        guard app.prefs.standbyRequiresAuth else {
            hide()
            return
        }

        isAuthenticating = true
        stopListeningForTouch()
        // The system's Touch ID / password prompt has to appear above StandBy.
        windows.forEach { $0.level = .normal }
        let context = LAContext()
        authContext = context
        context.localizedCancelTitle = "Keep StandBy"
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "close StandBy") { success, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isShown else { return }
                self.isAuthenticating = false
                self.authContext = nil
                if success {
                    self.hide()
                } else {
                    self.windows.forEach { $0.level = .screenSaver }
                    self.takeFocus()
                    self.listenForTouch()
                }
            }
        }
    }

    /// The content zooms toward you and fades, then the black lifts. `animated: false` closes at
    /// once, for when macOS locks or the Mac sleeps.
    func hide(animated: Bool = true) {
        guard isShown else { return }
        isShown = false
        app.isStandByShown = false
        handoverTask?.cancel()
        stopListeningForTouch()
        authContext?.invalidate()
        authContext = nil
        isAuthenticating = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        releaseDisplayAssertion()

        if let app = appBefore, app != .current, NSApp.isActive {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        appBefore = nil

        let closing = windows
        windows = []
        // Clicks go through to the desktop while it fades.
        closing.forEach { $0.ignoresMouseEvents = true }
        guard animated else {
            NSApp.presentationOptions = []
            closing.forEach { $0.orderOut(nil) }
            return
        }

        presentation.phase = .leaving
        Task { [weak self] in
            // The content starts going first, then the black lifts with the Dock and menu bar
            // coming back underneath it.
            try? await Task.sleep(for: .milliseconds(Motion.reduceMotion ? 0 : 100))
            if self?.isShown != true { NSApp.presentationOptions = [] }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.reduceMotion ? 0.2 : Motion.standbyFadeOut
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                closing.forEach { $0.animator().alphaValue = 0 }
            } completionHandler: {
                MainActor.assumeIsolated { closing.forEach { $0.orderOut(nil) } }
            }
        }
    }

    /// For snapshots: the window that shows the content.
    var contentWindow: NSWindow? {
        windows.first { $0.screen == Self.contentScreen } ?? windows.first
    }

    /// The built-in display if it's on, else the main screen.
    private static var contentScreen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    // MARK: Opening when idle

    private func watchIdle(minutes: Int) {
        idleTimer?.invalidate()
        idleTimer = nil
        guard minutes > 0 else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShown, !UserSession.isScreenLocked, !self.app.power.isLidClosed else { return }
                if Self.idleSeconds >= TimeInterval(minutes * 60) { self.show(fromIdle: true) }
            }
        }
    }

    /// Seconds since the last keyboard, mouse or trackpad input.
    private static var idleSeconds: TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// A borderless black window covering one screen, above everything else.
final class StandByWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
