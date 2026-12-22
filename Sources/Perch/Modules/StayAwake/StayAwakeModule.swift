import AppKit
import SwiftUI
import Observation

/// Switches `pmset disablesleep`, which keeps the Mac running even with the lid closed.
///
/// Safety: an optional timer, plus guards that let the Mac sleep again when the battery runs low
/// or it gets too hot (for example closed in a bag).
@MainActor
@Observable
final class StayAwakeModule: PerchModule {
    let id = "stay-awake"
    let title = "Stay Awake"
    let caption = "Keeps your Mac running, even with the lid closed"
    let tint = Palette.stayAwake

    private(set) var isOn = false
    private(set) var isBusy = false
    private(set) var notice: ModuleNotice?

    var symbol: String { isOn ? "sun.max.fill" : "moon.zzz.fill" }

    var statusText: String {
        if isBusy { return "Applying…" }
        return isOn ? "Keeps running with the lid closed" : "Sleeps normally"
    }

    var timer: AutoOffTimer? { autoOff }
    var defaultShortcut: KeyCombo? { .stayAwakeDefault }
    var privilegedCommands: [[String]] {
        [PMSet.command(disableSleep: false), PMSet.command(disableSleep: true)]
    }

    var followsAgents: Bool? { context.prefs.stayAwakeWithAgents }
    /// Saved, so after a relaunch Perch still knows to turn it off again.
    private(set) var isOnForAgents: Bool {
        didSet { context.defaults.set(isOnForAgents, forKey: Self.forAgentsKey) }
    }
    private static let forAgentsKey = "stay-awake.for-agents"
    /// How long agents have to be done before the Mac may sleep: you may answer, or one may pick
    /// up again by itself.
    private var agentsGrace: TimeInterval { TimeInterval(context.prefs.awakeGraceMinutes * 60) }
    @ObservationIgnored private var agentsAreWorking = false
    /// Starts at launch, so a relaunch gives running agents time to show up first.
    @ObservationIgnored private var agentsFinishedAt: Date? = .now
    /// When switching for agents last didn't work, or you cancelled its password prompt.
    @ObservationIgnored private var lastFollowFailure: Date?
    /// You (or a guard) turned it off while agents work; it stays off until they finish.
    @ObservationIgnored private var isOverruled = false

    @ObservationIgnored let autoOff: AutoOffTimer
    @ObservationIgnored private let context: ModuleContext
    @ObservationIgnored private var hasLoadedState = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastGuardAttempt: Date?
    /// What a timer or guard did while the lid was closed, shown once you're back.
    @ObservationIgnored private var missedMessage: HUDMessage?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(context: ModuleContext) {
        self.context = context
        isOnForAgents = context.defaults.bool(forKey: Self.forAgentsKey)
        autoOff = AutoOffTimer(storageKey: "timer.stay-awake", defaults: context.defaults)
        autoOff.onExpire = { [weak self] in
            await self?.endStayAwake(reason: "Timer ended")
        }
    }

    func start() {
        context.power.onChange.append { [weak self] in self?.checkGuards() }
        observeReturn()
        // pmset has no change notification, and `pmset -g` takes a few milliseconds,
        // so polling picks up changes made in the Terminal.
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refresh() async {
        guard !isBusy, let disabled = await PMSet.readSleepDisabled(), !isBusy else { return }
        // Turned off outside Perch, in the Terminal say: that overrules the agents as well.
        if hasLoadedState, isOn, !disabled { isOverruled = agentsAreWorking }
        isOn = disabled

        if !hasLoadedState {
            hasLoadedState = true
            // A timer saved by a previous run: re-arm it, or drop it if sleep was re-enabled meanwhile.
            if isOn { autoOff.resume() } else { autoOff.cancel() }
        } else if !isOn {
            autoOff.cancel()
        }
        if !isOn, isOnForAgents { isOnForAgents = false }
        checkGuards()
        await followAgents()
        // Opening the lid of a Mac that didn't sleep sends no wake notification.
        showMissedMessage()
    }

    // MARK: While agents work

    func agentsChanged(areWorking: Bool) {
        guard areWorking != agentsAreWorking else { return }
        agentsAreWorking = areWorking
        agentsFinishedAt = areWorking ? nil : .now
        if !areWorking { isOverruled = false }
        Task { await followAgents() }
    }

    func setFollowsAgents(_ on: Bool) async {
        if on {
            // It has to switch without you there, so without a password.
            context.access.refresh()
            if !context.access.isCurrent {
                do {
                    try context.access.installRule()
                } catch PrivilegeError.cancelled {
                    return
                } catch {
                    notice = ModuleNotice(kind: .error, message: error.localizedDescription)
                    return
                }
            }
            isOverruled = false
            lastFollowFailure = nil
            context.prefs.stayAwakeWithAgents = true
            await followAgents()
        } else {
            context.prefs.stayAwakeWithAgents = false
            if isOn, isOnForAgents { await setOn(false, source: .ui) }
        }
    }

    func takeOverFromAgents() {
        if isOnForAgents { isOnForAgents = false }
    }

    /// Turns on once agents work and off a while after they're done. Called when that changes
    /// and with every `refresh`, so a switch that couldn't happen at once still does.
    private func followAgents() async {
        guard hasLoadedState, !isBusy else { return }
        if context.prefs.stayAwakeWithAgents, !context.access.isCurrent {
            // Without the permission it would need your password every time.
            context.prefs.stayAwakeWithAgents = false
            notice = ModuleNotice(kind: .warning, message: "No longer stays awake for agents: the password-free permission is gone.")
        }
        // Not at every poll when it doesn't work.
        if let last = lastFollowFailure, Date.now.timeIntervalSince(last) < 5 * 60 { return }

        if agentsAreWorking {
            guard context.prefs.stayAwakeWithAgents, !isOn, !isOverruled, guardViolation() == nil else { return }
            await setOn(true, source: .automation(reason: "Agents working"), interactive: false)
            isOnForAgents = isOn
            lastFollowFailure = isOn ? nil : .now
        } else if isOn, isOnForAgents, Date.now.timeIntervalSince(agentsFinishedAt ?? .distantPast) >= agentsGrace {
            await endStayAwake(reason: "Agents finished")
            lastFollowFailure = isOn ? .now : nil
        }
    }

    func setOn(_ on: Bool, source: ToggleSource) async {
        await setOn(on, source: source, interactive: true)
    }

    private func setOn(_ on: Bool, source: ToggleSource, interactive: Bool) async {
        guard !isBusy else { return }

        if on, let reason = guardViolation() {
            debugLog(.awake, "not turned on: a guard says no", ["by": Self.logSource(source)])
            notice = ModuleNotice(kind: .warning, message: "Didn't turn on: \(reason).")
            context.hud.show(HUDMessage(symbol: "exclamationmark.triangle.fill", title: "Can't stay awake", value: reason, tint: Palette.danger))
            autoOff.cancel()
            return
        }

        isBusy = true
        defer { isBusy = false }

        do {
            try await context.access.run(
                PMSet.command(disableSleep: on),
                interactive: interactive,
                reason: on
                    ? "Perch wants to keep your Mac awake, even with the lid closed."
                    : "Perch wants to let your Mac sleep again."
            )
            isOn = on
            if !on {
                autoOff.cancel()
                isOnForAgents = false
                isOverruled = agentsAreWorking
            }

            if case .automation(let reason) = source {
                notice = ModuleNotice(kind: .info, message: "\(on ? "Turned on" : "Sleep turned back on") · \(reason)")
            } else {
                notice = nil
            }
            if source.announces { announce(source: source) }
            debugLog(.awake, "switched", [
                "on": .flag(on), "by": Self.logSource(source), "agents working": .flag(agentsAreWorking),
                "password-free": .flag(context.access.isCurrent),
            ])
        } catch PrivilegeError.cancelled {
            debugLog(.awake, "password prompt cancelled", ["on": .flag(on)])
            if on { autoOff.cancel() }
        } catch {
            debugLog(.awake, "switch failed", ["on": .flag(on), "error": .error(error)])
            if on { autoOff.cancel() }
            notice = ModuleNotice(kind: .error, message: error.localizedDescription)
            if source.announces {
                context.hud.show(HUDMessage(symbol: "exclamationmark.triangle.fill", title: title, value: "Failed", tint: Palette.danger))
            }
        }
    }

    /// Where a switch came from, for the debug log; an automatic one by its reason's kind only.
    private static func logSource(_ source: ToggleSource) -> LogValue {
        switch source {
        case .ui: .word("switch")
        case .shortcut: .word("shortcut")
        case .menu: .word("menu")
        case .automation: .word("automatic")
        }
    }

    func prepareForQuit() async {
        // A running timer can't fire once Perch is gone, so honour it now.
        guard isOn, context.prefs.restoreSleepOnQuit || autoOff.isRunning || isOnForAgents else { return }
        await setOn(false, source: .automation(reason: "Perch quit"))
    }

    // MARK: Safety guards

    /// Why staying awake is unsafe right now, if it is.
    func guardViolation() -> String? {
        let prefs = context.prefs
        let power = context.power
        if prefs.batteryGuardEnabled, !power.isOnACPower, let level = power.batteryLevel,
           level <= prefs.batteryGuardThreshold {
            return "Battery at \(level)%"
        }
        if prefs.heatGuardEnabled {
            switch power.thermalState {
            case .critical:
                return "Mac too hot"
            case .serious where power.isLidClosed:
                return "Hot with lid closed"
            default:
                break
            }
        }
        return nil
    }

    private func checkGuards() {
        guard isOn, !isBusy, let reason = guardViolation() else { return }
        // Don't retry every poll if the user dismissed the password prompt.
        if let last = lastGuardAttempt, Date().timeIntervalSince(last) < 5 * 60 { return }
        lastGuardAttempt = Date()
        Task { await endStayAwake(reason: reason) }
    }

    // MARK: Closed lid

    /// Turns Stay Awake off when its timer ends or a guard trips.
    ///
    /// macOS sleeps at the moment the lid closes. If that moment passed while Stay Awake was on,
    /// turning sleep back on doesn't bring it back, and the Mac would run in the bag until the
    /// battery is empty. So with the lid closed, Perch puts the Mac to sleep itself.
    private func endStayAwake(reason: String) async {
        await setOn(false, source: .automation(reason: reason))
        guard !isOn, context.power.closedLidShouldSleep else { return }

        // Give macOS a moment to apply the change. The lid may open meanwhile.
        try? await Task.sleep(for: .seconds(2))
        guard !isOn, context.power.closedLidShouldSleep else { return }

        // Set before sleeping: the wake notification can arrive as soon as the lid opens.
        let time = Date().formatted(date: .omitted, time: .shortened)
        missedMessage = HUDMessage(symbol: "moon.zzz.fill", title: "Slept \(time)", value: reason, tint: Palette.sleep)
        notice = ModuleNotice(kind: .info, message: "Slept with the lid closed · \(reason)")
        if await !PMSet.sleepNow() {
            missedMessage = nil
            notice = ModuleNotice(kind: .warning, message: "Couldn't sleep with the lid closed · \(reason)")
        }
    }

    /// The HUD shown while the lid was closed went by unseen, so it comes back on your return.
    private func observeReturn() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showMissedMessage() }
        })
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showMissedMessage() }
        })
    }

    /// Shows `missedMessage` once the lid is open and the screen unlocked.
    private func showMissedMessage() {
        guard let message = missedMessage else { return }
        Task { [weak self] in
            // Let the notch settle after waking or unlocking.
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, missedMessage == message,
                  !context.power.isLidClosed, !UserSession.isScreenLocked else { return }
            missedMessage = nil
            context.hud.show(message, for: 6)
        }
    }

    // MARK: HUD

    private func announce(source: ToggleSource) {
        if case .automation(let reason) = source, !isOn {
            context.hud.show(HUDMessage(symbol: "moon.zzz.fill", title: "Sleep on", value: reason, tint: Palette.sleep))
            return
        }
        var value = isOn ? "On" : "Off"
        if isOn, let duration = autoOff.duration {
            value += " · \(DurationFormat.preset(duration))"
        }
        context.hud.show(HUDMessage(symbol: symbol, title: title, value: value, tint: isOn ? tint : Palette.sleep))
    }

    #if DEBUG
    /// For rendering previews without touching pmset.
    func setPreviewState(isOn: Bool) {
        self.isOn = isOn
    }
    #endif
}
