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
    var notchShowsAgentActivity: Bool { didSet { save(notchShowsAgentActivity, .notchShowsAgentActivity) } }

    /// Agents' whole questions, plans and session names beside the camera, scrolling in a wider notch.
    var notchShowsFullAgentText: Bool { didSet { save(notchShowsFullAgentText, .notchShowsFullAgentText) } }

    /// The light under the notch while agents work, with a part for each.
    var notchLight: NotchLightStyle { didSet { save(notchLight.rawValue, .notchLight) } }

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

    // Coding agents
    /// Owls, or the plain loading dots.
    var agentLook: AgentLook { didSet { save(agentLook.rawValue, .agentLook) } }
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
    var hasLaunchedBefore: Bool { didSet { save(hasLaunchedBefore, .hasLaunchedBefore) } }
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
            Key.notchShowsBadge.rawValue: true,
            Key.notchShowsHUD.rawValue: true,
            Key.notchShowsAgentActivity.rawValue: true,
            Key.notchShowsFullAgentText.rawValue: false,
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
        ])

        notchEnabled = defaults.bool(forKey: Key.notchEnabled.rawValue)
        notchExpandsOnHover = defaults.bool(forKey: Key.notchExpandsOnHover.rawValue)
        notchShowsBadge = defaults.bool(forKey: Key.notchShowsBadge.rawValue)
        notchShowsHUD = defaults.bool(forKey: Key.notchShowsHUD.rawValue)
        notchShowsAgentActivity = defaults.bool(forKey: Key.notchShowsAgentActivity.rawValue)
        notchShowsFullAgentText = defaults.bool(forKey: Key.notchShowsFullAgentText.rawValue)
        notchLight = defaults.string(forKey: Key.notchLight.rawValue).flatMap(NotchLightStyle.init) ?? .off
        menuBarShowsCountdown = defaults.bool(forKey: Key.menuBarShowsCountdown.rawValue)
        batteryGuardEnabled = defaults.bool(forKey: Key.batteryGuardEnabled.rawValue)
        batteryGuardThreshold = defaults.integer(forKey: Key.batteryGuardThreshold.rawValue)
        heatGuardEnabled = defaults.bool(forKey: Key.heatGuardEnabled.rawValue)
        restoreSleepOnQuit = defaults.bool(forKey: Key.restoreSleepOnQuit.rawValue)
        agentLook = defaults.string(forKey: Key.agentLook.rawValue).flatMap(AgentLook.init) ?? .owls
        agentApprovalsInNotch = defaults.bool(forKey: Key.agentApprovalsInNotch.rawValue)
        agentApprovalsSkipWhenInFront = defaults.bool(forKey: Key.agentApprovalsSkipWhenInFront.rawValue)
        standbyIdleMinutes = defaults.integer(forKey: Key.standbyIdleMinutes.rawValue)
        standbyRequiresAuth = defaults.bool(forKey: Key.standbyRequiresAuth.rawValue)
        standbyLockAfterMinutes = defaults.integer(forKey: Key.standbyLockAfterMinutes.rawValue)
        setupPutOff = defaults.bool(forKey: Key.setupPutOff.rawValue)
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
        hasLaunchedBefore = defaults.bool(forKey: Key.hasLaunchedBefore.rawValue)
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
        case notchShowsFullAgentText, notchLight, agentLook
        case menuBarShowsCountdown
        case batteryGuardEnabled, batteryGuardThreshold, heatGuardEnabled, restoreSleepOnQuit
        case agentApprovalsInNotch, agentApprovalsSkipWhenInFront, agentShowsFinished
        case agentAskSound, agentDoneSound
        case stayAwakeWithAgents, awakeForScripts, awakeForServers, awakeForWaiting, awakeGraceMinutes
        case dataDailyLimitMB, dataAppLimitMB
        case standbyIdleMinutes, standbyRequiresAuth, standbyLockAfterMinutes
        case hasLaunchedBefore, asksPasswordEveryTime, installedRuleDigest, shortcuts
        case setupPutOff
    }

    private func save(_ value: Any?, _ key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }
}
