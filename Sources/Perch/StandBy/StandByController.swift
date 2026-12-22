import AppKit
import CoreGraphics
import Carbon.HIToolbox
import IOKit.pwr_mgt
import LocalAuthentication
import OpenDirectory
import SwiftUI

/// StandBy: a full-screen status screen (clock, agents, Stay Awake, battery), like StandBy on
/// iPhone. It opens from a shortcut, the menu, or after the Mac has been idle for a while.
///
/// While it shows, it keeps the display on, so the screen saver and macOS's own lock don't start.
/// With "Ask for Touch ID" on (the default) closing it needs Touch ID (a touch of the sensor, with
/// nothing to click first) or the password, and it holds the Mac like a kiosk meanwhile (see
/// `Kiosk`): no app switching, Force Quit, Spotlight or Mission Control, and StandBy takes the
/// front back from anything that gets there. Without Accessibility access it can't swallow the
/// keyboard as a lock screen does, and force-quitting Perch still gets past it. After a while (10
/// minutes by default) it hands over to the real lock by turning the display off, unless Stay
/// Awake or Screen On is on. It closes itself whenever macOS locks or the Mac sleeps, so you never
/// have to unlock twice.
@MainActor
final class StandByController {
    private let app: AppModel
    private var windows: [StandByWindow] = []
    private var keyMonitor: Any?
    private var idleTimer: Timer?
    private var assertionID = IOPMAssertionID(0)
    /// The password field shows.
    private var isAuthenticating = false
    private var passwordTimeout: Task<Void, Never>?
    private var touchTask: Task<Void, Never>?
    private let kiosk = Kiosk()
    private let inputBlocker = InputBlocker()
    private var activationObserver: NSObjectProtocol?
    /// The app you were in when StandBy opened, which gets the keyboard back.
    private var appBefore: NSRunningApplication?
    private var handoverTask: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The content's entrance and exit, new for each time StandBy opens.
    private var presentation = StandByPresentation()
    private(set) var isShown = false
    /// When it last closed. A touch of the Touch ID sensor isn't input macOS counts, so right after
    /// closing that way the Mac still looks idle.
    private var closedAt = Date.distantPast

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
            MainActor.assumeIsolated { self?.hide(animated: false, reason: "macOS locked") }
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
            MainActor.assumeIsolated { self?.hide(animated: false, reason: "sleep") }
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
        let started = Date.now
        defer {
            debugLog(.standby, "shown", [
                "on screen": .flag(onScreen), "from idle": .flag(fromIdle), "touch id": .flag(requiresAuth),
                "screens": .number(NSScreen.screens.count), "took": .seconds(Date.now.timeIntervalSince(started)),
                "active": .flag(NSApp.isActive), "kiosk": .flag(kiosk.isEngaged), "key blocking": .flag(inputBlocker.isRunning),
                "accessibility": .flag(InputBlocker.isAllowed),
            ])
        }
        // Snapshots pretend, to show the line about it.
        if onScreen { app.inputBlockingAllowed = InputBlocker.isAllowed }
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
        if requiresAuth {
            kiosk.engage()
            holdTheFront()
        } else {
            takeFocus()
            NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        }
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

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            return MainActor.assumeIsolated { self?.keyPassesOn(keyCode) ?? false } ? event : nil
        }

        scheduleHandover(after: app.prefs.standbyLockAfterMinutes)
        if requiresAuth {
            listenForTouch()
            // With Accessibility access, keys and gestures stop before macOS sees them.
            inputBlocker.start(onKey: { [weak self] in self?.requestDismiss() })
        }
    }

    /// While the password field shows, keys go to it (Escape puts it away); otherwise a key
    /// closes StandBy, or asks for Touch ID or the password, and goes nowhere.
    private func keyPassesOn(_ keyCode: UInt16) -> Bool {
        guard isAuthenticating else {
            requestDismiss()
            return false
        }
        if keyCode == UInt16(kVK_Escape) {
            cancelPassword()
            return false
        }
        expirePassword()
        return true
    }

    // MARK: Holding the front

    /// Takes the front back, kiosk options and all, the moment another app gets there. Those
    /// options only hold while Perch is the active app.
    private func holdTheFront() {
        let workspace = NSWorkspace.shared.notificationCenter
        activationObserver = workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                // An app of its own, not the password prompt or the like.
                guard let self, self.isShown, let app, app != .current, app.activationPolicy == .regular else { return }
                self.kiosk.reassert()
                self.takeFocus()
                // Not which app: that says what you use.
                debugLog(.standby, "took the front back from another app", ["got it": .flag(NSApp.isActive)])
            }
        }
    }

    private func letGoOfTheFront() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        kiosk.disengage()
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
                onDismiss: { [weak self] in self?.requestDismiss() },
                onPassword: { [weak self] in self?.submitPassword($0) }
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
            window.orderFrontRegardless()
        }
        old.forEach { $0.orderOut(nil) }
        // The sensor's view went with its window; `listenForTouch` starts over.
        presentation.touchID?.invalidate()
        presentation.touchID = nil
        takeFocus()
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
                // It goes on listening while the password field shows.
                guard !Task.isCancelled, let self, self.isShown else { return }
                guard self.canListenForTouch else {
                    // It stopped listening when it lost focus; start afresh once it's back.
                    if self.presentation.touchID != nil {
                        debugLog(.standby, "touch id lost focus", [
                            "active": .flag(NSApp.isActive), "key": .flag(self.contentWindow?.isKeyWindow ?? false),
                            "visible": .flag(self.contentWindow?.occlusionState.contains(.visible) ?? false),
                        ])
                    }
                    self.presentation.touchID?.invalidate()
                    self.presentation.touchID = nil
                    self.takeFocus()
                    continue
                }
                // Don't keep at it when it fails every time at once.
                guard self.presentation.touchID == nil, quickFailures < 5 else { continue }

                let context = LAContext()
                var unavailable: NSError?
                guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &unavailable) else {
                    quickFailures += 1
                    debugLog(.standby, "touch id unavailable", ["error": unavailable.map { .error($0) } ?? .word("-"), "tries": .number(quickFailures)])
                    continue
                }
                self.presentation.touchID = context
                // The view has to be in the window first: it's what keeps the dialog away.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                let started = Date.now
                debugLog(.standby, "touch id listening")
                context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "close StandBy") { touched, error in
                    let failure = error.map { LogValue.error($0) } ?? .word("-")
                    Task { @MainActor [weak self] in
                        guard let self, self.isShown, self.presentation.touchID === context else { return }
                        self.presentation.touchID = nil
                        debugLog(.standby, "touch id ended", [
                            "touched": .flag(touched), "error": failure, "after": .seconds(Date.now.timeIntervalSince(started)),
                        ])
                        if touched { self.hide(reason: "touch id") } else { quickFailures = Date.now.timeIntervalSince(started) > 5 ? 0 : quickFailures + 1 }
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
    ///
    /// Stay Awake and Screen On say the Mac should keep going, so the minutes only count while
    /// both are off, and start over when they are.
    private func scheduleHandover(after minutes: Int) {
        handoverTask?.cancel()
        guard minutes > 0 else { return }
        handoverTask = Task { [weak self] in
            var countsFrom = Date.now
            while true {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.isShown else { return }
                countsFrom = Self.handoverCountsFrom(countsFrom, keepsGoing: self.app.keepsGoing)
                if Date.now.timeIntervalSince(countsFrom) >= TimeInterval(minutes * 60) { break }
            }
            guard let self else { return }
            debugLog(.standby, "handing over to the macOS lock", ["after minutes": .number(minutes)])
            self.releaseDisplayAssertion()
            _ = await Shell.run("/usr/bin/pmset", ["displaysleepnow"])
        }
    }

    /// Since when the minutes until the macOS lock count.
    nonisolated static func handoverCountsFrom(_ previous: Date, keepsGoing: Bool, now: Date = .now) -> Date {
        keepsGoing ? now : previous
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
            hide(reason: "click or key")
            return
        }

        // The password is asked inside StandBy: the system's dialog would need StandBy to step
        // down, and anything could be clicked meanwhile.
        debugLog(.standby, "password asked", ["touch id listening": .flag(presentation.touchID != nil)])
        isAuthenticating = true
        inputBlocker.passesTyping = true
        presentation.asksPassword = true
        takeFocus()
        expirePassword()
    }

    /// Puts the password field away after half a minute without a key.
    private func expirePassword() {
        passwordTimeout?.cancel()
        passwordTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.cancelPassword()
        }
    }

    #if DEBUG
    func cancelPasswordForCheck() { cancelPassword() }
    var isBlockingInput: Bool { inputBlocker.isRunning }
    #endif

    private func cancelPassword() {
        guard isAuthenticating, !presentation.isCheckingPassword else { return }
        debugLog(.standby, "password put away")
        passwordTimeout?.cancel()
        isAuthenticating = false
        inputBlocker.passesTyping = false
        presentation.asksPassword = false
    }

    /// Checks the password with Open Directory, the way the login window does. Each wrong one
    /// waits a little longer before the next try.
    private func submitPassword(_ password: String) {
        guard isAuthenticating, !presentation.isCheckingPassword else { return }
        passwordTimeout?.cancel()
        presentation.isCheckingPassword = true
        let user = NSUserName()
        let wrongSoFar = presentation.wrongPasswords
        Task { [weak self] in
            let isRight = await Task.detached { Self.isPassword(password, of: user) }.value
            if !isRight { try? await Task.sleep(for: .seconds(min(1 + wrongSoFar, 10))) }
            guard let self, self.isShown else { return }
            self.presentation.isCheckingPassword = false
            // Right or wrong only, never the password or its length.
            debugLog(.standby, "password checked", ["right": .flag(isRight), "wrong before": .number(wrongSoFar)])
            if isRight {
                self.hide(reason: "password")
            } else {
                self.presentation.wrongPasswords += 1
                self.expirePassword()
            }
        }
    }

    nonisolated static func isPassword(_ password: String, of user: String) -> Bool {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil)
        else { return false }
        return (try? record.verifyPassword(password)) != nil
    }

    /// The content zooms toward you and fades, then the black lifts. `animated: false` closes at
    /// once, for when macOS locks or the Mac sleeps.
    func hide(animated: Bool = true, reason: StaticString = "other") {
        guard isShown else { return }
        debugLog(.standby, "hidden", ["reason": .word(reason), "animated": .flag(animated)])
        isShown = false
        closedAt = .now
        app.isStandByShown = false
        handoverTask?.cancel()
        stopListeningForTouch()
        inputBlocker.stop()
        passwordTimeout?.cancel()
        isAuthenticating = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        releaseDisplayAssertion()
        // Before the app you were in comes back, which would take the front.
        letGoOfTheFront()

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
                let idle = Self.idleSeconds, sinceClosed = Date.now.timeIntervalSince(self.closedAt)
                if Self.opensWhenIdle(idle: idle, sinceClosed: sinceClosed, minutes: minutes) {
                    debugLog(.standby, "opening when idle", ["idle": .seconds(idle), "since closed": .seconds(sinceClosed)])
                    self.show(fromIdle: true)
                }
            }
        }
    }

    /// Idle for `minutes`, counting from when StandBy last closed at the latest.
    nonisolated static func opensWhenIdle(idle: TimeInterval, sinceClosed: TimeInterval, minutes: Int) -> Bool {
        min(idle, sinceClosed) >= TimeInterval(minutes * 60)
    }

    /// Seconds since the last keyboard, mouse or trackpad input.
    private static var idleSeconds: TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// A borderless black window covering one screen, above everything else.
final class StandByWindow: NSWindow {
    /// The level of the windows that shield the screen when it's captured: above the Dock, menus,
    /// screen savers and every app's windows.
    static let shieldLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = Self.shieldLevel
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        // On every Space, and with every app, full-screen ones included.
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        if #available(macOS 15, *) { behavior.insert(.canJoinAllApplications) }
        collectionBehavior = behavior
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
