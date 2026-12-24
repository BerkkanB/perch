import Foundation
import Observation

/// User settings, saved to `UserDefaults` as they change.
@MainActor
@Observable
final class Preferences {
    // Notch
    var notchEnabled: Bool { didSet { save(notchEnabled, .notchEnabled) } }
    var notchExpandsOnHover: Bool { didSet { save(notchExpandsOnHover, .notchExpandsOnHover) } }
    var notchShowsBadge: Bool { didSet { save(notchShowsBadge, .notchShowsBadge) } }
    var notchShowsHUD: Bool { didSet { save(notchShowsHUD, .notchShowsHUD) } }
    var agentDisplay: AgentDisplay { didSet { save(agentDisplay.rawValue, .agentDisplay) } }
    var agentParts: AgentParts { didSet { save(agentParts.rawValue, .agentParts) } }
    /// How long the notch shows what just happened.
    var agentEventSeconds: Int { didSet { save(agentEventSeconds, .agentEventSeconds) } }
    var notchWing: Double { didSet { save(notchWing, .notchWing) } }
    /// Owls, or the plain loading dots.
    var agentLook: AgentLook { didSet { save(agentLook.rawValue, .agentLook) } }
    var showsOwls: Bool { agentLook == .owls }
    /// A character of your own in the owls' place: its file's name in `CharacterLibrary`.
    var ownCharacter: String? { didSet { save(ownCharacter, .ownCharacter) } }
    /// The two as one choice: "owls", "dots", or the name of one of your own.
    var character: String {
        get { agentLook == .dots ? "dots" : ownCharacter ?? "owls" }
        set {
            agentLook = newValue == "dots" ? .dots : .owls
            if newValue != "dots" { ownCharacter = newValue == "owls" ? nil : newValue }
        }
    }
    var sessionOrder: SessionOrder { didSet { save(sessionOrder.rawValue, .sessionOrder) } }

    /// Agents' whole questions, plans and session names beside the camera, in a wider notch.
    var notchShowsFullAgentText: Bool { didSet { save(notchShowsFullAgentText, .notchShowsFullAgentText) } }

    /// The display the notch is on.
    var notchScreen: NotchScreen { didSet { save(notchScreen.rawValue, .notchScreen) } }

    /// On a display without a notch, it stays away from full-screen apps.
    var notchHidesInFullScreen: Bool { didSet { save(notchHidesInFullScreen, .notchHidesInFullScreen) } }

    /// The light under the notch while agents work, with a part for each.
    var notchLight: NotchLightStyle { didSet { save(notchLight.rawValue, .notchLight) } }
    /// A glow around each session in the open notch, in its state color.
    var sessionGlow: Bool { didSet { save(sessionGlow, .sessionGlow) } }

    /// Storage, memory and network in the open notch, not only when one is about to run out.
    var notchShowsReadings: Bool { didSet { save(notchShowsReadings, .notchShowsReadings) } }

    // Menu bar
    var menuBarShowsCountdown: Bool { didSet { save(menuBarShowsCountdown, .menuBarShowsCountdown) } }

    // Stay Awake safety
    var batteryGuardEnabled: Bool { didSet { save(batteryGuardEnabled, .batteryGuardEnabled) } }
    var batteryGuardThreshold: Int { didSet { save(batteryGuardThreshold, .batteryGuardThreshold) } }
    var heatGuardEnabled: Bool { didSet { save(heatGuardEnabled, .heatGuardEnabled) } }
    var restoreSleepOnQuit: Bool { didSet { save(restoreSleepOnQuit, .restoreSleepOnQuit) } }

    // StandBy
    /// Minutes of inactivity before StandBy opens by itself; 0 means never.
    var standbyIdleMinutes: Int { didSet { save(standbyIdleMinutes, .standbyIdleMinutes) } }
    var standbyRequiresAuth: Bool { didSet { save(standbyRequiresAuth, .standbyRequiresAuth) } }
    /// Minutes after which StandBy lets macOS's real lock take over; 0 means never.
    var standbyLockAfterMinutes: Int { didSet { save(standbyLockAfterMinutes, .standbyLockAfterMinutes) } }
    /// "Not now" on the setup the notch offers until Claude Code is connected.
    var setupPutOff: Bool { didSet { save(setupPutOff, .setupPutOff) } }
    var checksForUpdates: Bool { didSet { save(checksForUpdates, .checksForUpdates) } }
    /// The version you said "Later" to, and the last one a notification told you about.
    var putOffUpdate: String? { didSet { save(putOffUpdate, .putOffUpdate) } }
    var notifiedUpdate: String? { didSet { save(notifiedUpdate, .notifiedUpdate) } }
    /// The version that ran last; nil on the first launch, and up to 0.2.0, which didn't note it.
    var lastVersion: String? { didSet { save(lastVersion, .lastVersion) } }
    /// Perch had Accessibility access when it last looked. macOS may take it back after an update.
    var hadInputBlocking: Bool { didSet { save(hadInputBlocking, .hadInputBlocking) } }
    /// Writes what Perch does to ~/Library/Logs/Perch, for finding bugs (see `DebugLog`).
    var debugLog: Bool {
        didSet {
            save(debugLog, .debugLog)
            DebugLog.shared.isEnabled = debugLog
        }
    }

    // Coding agents
    var agentApprovalsInNotch: Bool { didSet { save(agentApprovalsInNotch, .agentApprovalsInNotch) } }
    /// Leave approvals to the agent's own prompt while the app it runs in is in front.
    var agentApprovalsSkipWhenInFront: Bool { didSet { save(agentApprovalsSkipWhenInFront, .agentApprovalsSkipWhenInFront) } }
    var agentShowsFinished: Bool { didSet { save(agentShowsFinished, .agentShowsFinished) } }

    /// System sounds by name; empty for none.
    var agentAskSound: String { didSet { save(agentAskSound, .agentAskSound) } }
    var agentDoneSound: String { didSet { save(agentDoneSound, .agentDoneSound) } }
    /// Keep the Mac awake for as long as agents get something done.
    var stayAwakeWithAgents: Bool { didSet { save(stayAwakeWithAgents, .stayAwakeWithAgents) } }
    /// What counts for that, besides agents and subagents at work.
    var awakeForScripts: Bool { didSet { save(awakeForScripts, .awakeForScripts) } }
    var awakeForServers: Bool { didSet { save(awakeForServers, .awakeForServers) } }
    var awakeForWaiting: Bool { didSet { save(awakeForWaiting, .awakeForWaiting) } }
    /// Minutes to stay awake after the last of it is done.
    var awakeGraceMinutes: Int { didSet { save(awakeGraceMinutes, .awakeGraceMinutes) } }

    // Data alerts, in megabytes; 0 means off.
    var dataDailyLimitMB: Int { didSet { save(dataDailyLimitMB, .dataDailyLimitMB) } }
    /// For one app within `DataAlerts.window`.
    var dataAppLimitMB: Int { didSet { save(dataAppLimitMB, .dataAppLimitMB) } }

    // Bookkeeping
    /// You removed the password-free permission, so switching doesn't bring it back.
    var asksPasswordEveryTime: Bool { didSet { save(asksPasswordEveryTime, .asksPasswordEveryTime) } }
    var installedRuleDigest: String? { didSet { save(installedRuleDigest, .installedRuleDigest) } }

    /// Shortcut overrides by name. A missing name means "use the default"; a stored `nil` combo
    /// means the user cleared it.
    private(set) var shortcuts: [String: StoredShortcut] {
        didSet { save(try? JSONEncoder().encode(shortcuts), .shortcuts) }
    }

    struct StoredShortcut: Codable, Equatable {
        var combo: KeyCombo?
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.notchEnabled.rawValue: true,
            Key.notchExpandsOnHover.rawValue: true,
            Key.notchHidesInFullScreen.rawValue: true,
            Key.notchShowsBadge.rawValue: true,
            Key.notchShowsHUD.rawValue: true,
            Key.notchShowsAgentActivity.rawValue: true,
            Key.notchShowsFullAgentText.rawValue: false,
            Key.agentEventSeconds.rawValue: 8,
            Key.notchWing.rawValue: NotchWidth.standard,
            Key.menuBarShowsCountdown.rawValue: true,
            Key.batteryGuardEnabled.rawValue: true,
            Key.batteryGuardThreshold.rawValue: 15,
            Key.heatGuardEnabled.rawValue: true,
            Key.restoreSleepOnQuit.rawValue: false,
            Key.agentApprovalsInNotch.rawValue: true,
            // Off: the app in front may be showing another session than the one that asks.
            Key.agentApprovalsSkipWhenInFront.rawValue: false,
            Key.standbyIdleMinutes.rawValue: 0,
            Key.standbyRequiresAuth.rawValue: true,
            Key.standbyLockAfterMinutes.rawValue: 10,
            Key.agentShowsFinished.rawValue: true,
            Key.agentAskSound.rawValue: "Funk",
            Key.agentDoneSound.rawValue: "Glass",
            Key.awakeForScripts.rawValue: true,
            Key.awakeForServers.rawValue: false,
            Key.awakeForWaiting.rawValue: false,
            Key.awakeGraceMinutes.rawValue: 1,
            Key.dataDailyLimitMB.rawValue: 0,
            Key.dataAppLimitMB.rawValue: 1000,
            Key.checksForUpdates.rawValue: true,
        ])

        notchEnabled = defaults.bool(forKey: Key.notchEnabled.rawValue)
        notchExpandsOnHover = defaults.bool(forKey: Key.notchExpandsOnHover.rawValue)
        notchShowsBadge = defaults.bool(forKey: Key.notchShowsBadge.rawValue)
        notchShowsHUD = defaults.bool(forKey: Key.notchShowsHUD.rawValue)
        notchShowsFullAgentText = defaults.bool(forKey: Key.notchShowsFullAgentText.rawValue)
        notchLight = defaults.string(forKey: Key.notchLight.rawValue).flatMap(NotchLightStyle.init) ?? .glow
        sessionGlow = defaults.bool(forKey: Key.sessionGlow.rawValue)
        notchShowsReadings = defaults.bool(forKey: Key.notchShowsReadings.rawValue)
        // Before there were three choices this was a switch, on or off.
        agentDisplay = defaults.string(forKey: Key.agentDisplay.rawValue).flatMap(AgentDisplay.init)
            ?? (defaults.bool(forKey: Key.notchShowsAgentActivity.rawValue) ? .always : .never)
        agentParts = defaults.string(forKey: Key.agentParts.rawValue).flatMap(AgentParts.init) ?? .both
        agentEventSeconds = defaults.integer(forKey: Key.agentEventSeconds.rawValue)
        notchWing = min(max(defaults.double(forKey: Key.notchWing.rawValue), NotchWidth.range.lowerBound), NotchWidth.range.upperBound)
        agentLook = defaults.string(forKey: Key.agentLook.rawValue).flatMap(AgentLook.init) ?? .owls
        ownCharacter = defaults.string(forKey: Key.ownCharacter.rawValue)
        sessionOrder = defaults.string(forKey: Key.sessionOrder.rawValue).flatMap(SessionOrder.init) ?? .needsYou
        notchScreen = defaults.string(forKey: Key.notchScreen.rawValue).flatMap(NotchScreen.init) ?? .pointer
        notchHidesInFullScreen = defaults.bool(forKey: Key.notchHidesInFullScreen.rawValue)
        menuBarShowsCountdown = defaults.bool(forKey: Key.menuBarShowsCountdown.rawValue)
        batteryGuardEnabled = defaults.bool(forKey: Key.batteryGuardEnabled.rawValue)
        batteryGuardThreshold = defaults.integer(forKey: Key.batteryGuardThreshold.rawValue)
        heatGuardEnabled = defaults.bool(forKey: Key.heatGuardEnabled.rawValue)
        restoreSleepOnQuit = defaults.bool(forKey: Key.restoreSleepOnQuit.rawValue)
        agentApprovalsInNotch = defaults.bool(forKey: Key.agentApprovalsInNotch.rawValue)
        agentApprovalsSkipWhenInFront = defaults.bool(forKey: Key.agentApprovalsSkipWhenInFront.rawValue)
        standbyIdleMinutes = defaults.integer(forKey: Key.standbyIdleMinutes.rawValue)
        standbyRequiresAuth = defaults.bool(forKey: Key.standbyRequiresAuth.rawValue)
        standbyLockAfterMinutes = defaults.integer(forKey: Key.standbyLockAfterMinutes.rawValue)
        setupPutOff = defaults.bool(forKey: Key.setupPutOff.rawValue)
        debugLog = defaults.bool(forKey: Key.debugLog.rawValue)
        checksForUpdates = defaults.bool(forKey: Key.checksForUpdates.rawValue)
        putOffUpdate = defaults.string(forKey: Key.putOffUpdate.rawValue)
        notifiedUpdate = defaults.string(forKey: Key.notifiedUpdate.rawValue)
        lastVersion = defaults.string(forKey: Key.lastVersion.rawValue)
        hadInputBlocking = defaults.bool(forKey: Key.hadInputBlocking.rawValue)
        agentShowsFinished = defaults.bool(forKey: Key.agentShowsFinished.rawValue)
        agentAskSound = defaults.string(forKey: Key.agentAskSound.rawValue) ?? ""
        agentDoneSound = defaults.string(forKey: Key.agentDoneSound.rawValue) ?? ""
        stayAwakeWithAgents = defaults.bool(forKey: Key.stayAwakeWithAgents.rawValue)
        awakeForScripts = defaults.bool(forKey: Key.awakeForScripts.rawValue)
        awakeForServers = defaults.bool(forKey: Key.awakeForServers.rawValue)
        awakeForWaiting = defaults.bool(forKey: Key.awakeForWaiting.rawValue)
        awakeGraceMinutes = defaults.integer(forKey: Key.awakeGraceMinutes.rawValue)
        dataDailyLimitMB = defaults.integer(forKey: Key.dataDailyLimitMB.rawValue)
        dataAppLimitMB = defaults.integer(forKey: Key.dataAppLimitMB.rawValue)
        asksPasswordEveryTime = defaults.bool(forKey: Key.asksPasswordEveryTime.rawValue)
        installedRuleDigest = defaults.string(forKey: Key.installedRuleDigest.rawValue)
        shortcuts = defaults.data(forKey: Key.shortcuts.rawValue)
            .flatMap { try? JSONDecoder().decode([String: StoredShortcut].self, from: $0) } ?? [:]
    }

    func shortcut(for name: String, fallback: KeyCombo?) -> KeyCombo? {
        if let stored = shortcuts[name] { return stored.combo }
        return fallback
    }

    func setShortcut(_ combo: KeyCombo?, for name: String) {
        shortcuts[name] = StoredShortcut(combo: combo)
    }

    func resetShortcut(for name: String) {
        shortcuts[name] = nil
    }

    // MARK: Storage

    private enum Key: String {
        case notchEnabled, notchExpandsOnHover, notchShowsBadge, notchShowsHUD, notchShowsAgentActivity
        case notchShowsFullAgentText, notchLight, sessionGlow,notchShowsReadings, agentLook, ownCharacter
        case agentDisplay, agentParts, agentEventSeconds, notchWing, sessionOrder, notchScreen, notchHidesInFullScreen
        case menuBarShowsCountdown
        case batteryGuardEnabled, batteryGuardThreshold, heatGuardEnabled, restoreSleepOnQuit
        case agentApprovalsInNotch, agentApprovalsSkipWhenInFront, agentShowsFinished
        case agentAskSound, agentDoneSound
        case stayAwakeWithAgents, awakeForScripts, awakeForServers, awakeForWaiting, awakeGraceMinutes
        case dataDailyLimitMB, dataAppLimitMB
        case standbyIdleMinutes, standbyRequiresAuth, standbyLockAfterMinutes
        case asksPasswordEveryTime, installedRuleDigest, shortcuts
        case setupPutOff, debugLog, checksForUpdates, putOffUpdate, notifiedUpdate, lastVersion, hadInputBlocking
    }

    private func save(_ value: Any?, _ key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }
}
