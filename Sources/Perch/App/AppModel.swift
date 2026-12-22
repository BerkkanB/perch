import AppKit
import Observation
import SwiftUI

/// Owns the shared services and the modules; the UI layers read everything from here.
@MainActor
@Observable
final class AppModel {
    static let menuShortcutName = "open-menu"
    static let standbyShortcutName = "standby"

    let prefs: Preferences
    let power = PowerMonitor()
    let system = SystemMonitor()
    let hud = HUDCenter()
    let traffic: TrafficMonitor
    let access: PrivilegedAccess
    let loginItem = LoginItem()
    let hotKeys = HotKeyCenter.shared
    let agents: AgentCenter

    let stayAwake: StayAwakeModule
    let modules: [any PerchModule]

    /// StandBy covers the screens. The notch and the menu panel stay away meanwhile: both sit above
    /// its password prompt, where anyone could answer an agent.
    var isStandByShown = false

    /// The notch shows its light with sample agents for a moment, as a style was just picked.
    private(set) var isPreviewingNotchLight = false
    @ObservationIgnored private var notchLightPreview: Task<Void, Never>?

    func previewNotchLight() {
        notchLightPreview?.cancel()
        isPreviewingNotchLight = true
        notchLightPreview = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.isPreviewingNotchLight = false
        }
    }

    // Hooks the AppDelegate fills in, so views can reach windows they don't own.
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var openSettingsTab: (SettingsTab) -> Void = { _ in }
    @ObservationIgnored var toggleMenu: () -> Void = {}
    @ObservationIgnored var openStandBy: () -> Void = {}
    @ObservationIgnored var closeTransientUI: () -> Void = {}

    init(defaults: UserDefaults = .standard) {
        prefs = Preferences(defaults: defaults)
        access = PrivilegedAccess(prefs: prefs)
        agents = AgentCenter(prefs: prefs, hud: hud)
        traffic = TrafficMonitor(prefs: prefs, system: system, hud: hud)

        let context = ModuleContext(prefs: prefs, access: access, power: power, hud: hud, defaults: defaults)
        stayAwake = StayAwakeModule(context: context)
        modules = Self.makeModules(stayAwake: stayAwake, context: context)
        access.commands = modules.flatMap(\.privilegedCommands)
    }

    /// The registry. Add new tools here; the first one gets the large controls in the notch.
    private static func makeModules(stayAwake: StayAwakeModule, context: ModuleContext) -> [any PerchModule] {
        [
            stayAwake,
            ScreenOnModule(context: context),
        ]
    }

    var primary: any PerchModule { modules[0] }
    var secondary: [any PerchModule] { Array(modules.dropFirst()) }

    func start() {
        power.start()
        system.start()
        modules.forEach { $0.start() }
        registerShortcuts()
        // Snapshot runs of a debug build must not take the agent socket from the running app.
        if !CommandLine.arguments.contains("--snapshot") {
            agents.start()
            traffic.start()
            observeChanges { [weak self] in
                guard let self else { return }
                let areWorking = agents.isGettingWorkDone
                DispatchQueue.main.async { self.stayAwake.agentsChanged(areWorking: areWorking) }
            }
        }
    }

    /// StandBy may stop keys and gestures (Accessibility). macOS doesn't announce changes, so
    /// it's read again whenever the notch opens or the setup asks.
    var inputBlockingAllowed = InputBlocker.isAllowed

    /// What's left to set up: Claude Code connected, and for StandBy's Touch ID lock, the
    /// keyboard. The notch offers it until it's done or put off.
    var needsSetup: Bool {
        guard !prefs.setupPutOff else { return false }
        return !agents.claude.isConnected || (prefs.standbyRequiresAuth && !inputBlockingAllowed)
    }

    func refreshAll() {
        inputBlockingAllowed = InputBlocker.isAllowed
        access.refresh()
        loginItem.refresh()
        system.update()
        for module in modules {
            Task { await module.refresh() }
        }
    }

    // MARK: Agent sessions

    /// A click on a session: one that waits for you opens in its app, where you answer; any other
    /// lists its agents and steps.
    func sessionClicked(_ session: AgentSession) {
        if session.shownState == .waiting {
            openInApp(session)
        } else {
            withAnimation(Motion.hover) { agents.toggleDetails(of: session.id) }
        }
    }

    /// Opens a session in the app it runs in. A request held in the notch goes to the app's own
    /// prompt.
    func openInApp(_ session: AgentSession) {
        if session.approval != nil {
            agents.answerInApp(session.id)
        } else {
            agents.jump(to: session.id)
        }
        closeTransientUI()
    }

    // MARK: Shortcuts

    func shortcut(for module: any PerchModule) -> KeyCombo? {
        prefs.shortcut(for: module.id, fallback: module.defaultShortcut)
    }

    var menuShortcut: KeyCombo? {
        prefs.shortcut(for: Self.menuShortcutName, fallback: nil)
    }

    func registerShortcuts() {
        for module in modules {
            hotKeys.set(module.id, combo: shortcut(for: module)) { [weak module] in
                guard let module else { return }
                Task { await module.toggle(source: .shortcut) }
            }
        }
        hotKeys.set(Self.menuShortcutName, combo: menuShortcut) { [weak self] in
            self?.toggleMenu()
        }
        hotKeys.set(Self.standbyShortcutName, combo: prefs.shortcut(for: Self.standbyShortcutName, fallback: nil)) { [weak self] in
            self?.openStandBy()
        }
        registerApprovalShortcuts()
    }

    // MARK: Approval shortcuts

    /// The request the notch opened for, while its buttons work from the keyboard. Only then are
    /// their shortcuts registered, so the same keys keep working in other apps the rest of the time.
    @ObservationIgnored private var requestTakingShortcuts: (sessionID: String, approval: PendingApproval)?

    /// The button's shortcut, if you set one that no other of these buttons has.
    func shortcut(for action: ApprovalAction) -> KeyCombo? {
        guard let combo = storedShortcut(for: action) else { return nil }
        return ApprovalAction.allCases.contains { $0 != action && storedShortcut(for: $0) == combo } ? nil : combo
    }

    var hasSameApprovalShortcuts: Bool {
        ApprovalAction.allCases.contains { storedShortcut(for: $0) != nil && shortcut(for: $0) == nil }
    }

    private func storedShortcut(for action: ApprovalAction) -> KeyCombo? {
        prefs.shortcut(for: action.shortcutName, fallback: nil)
    }

    func startApprovalShortcuts(for approval: PendingApproval, of sessionID: String) {
        requestTakingShortcuts = (sessionID, approval)
        registerApprovalShortcuts()
    }

    /// Does nothing when another request took over meanwhile.
    func stopApprovalShortcuts(for approval: PendingApproval) {
        guard requestTakingShortcuts?.approval.id == approval.id else { return }
        requestTakingShortcuts = nil
        registerApprovalShortcuts()
    }

    private func registerApprovalShortcuts() {
        for action in ApprovalAction.allCases {
            let isUsable = requestTakingShortcuts.map { action.applies(to: $0.approval) } ?? false
            hotKeys.set(action.shortcutName, combo: isUsable ? shortcut(for: action) : nil) { [weak self] in
                self?.answerWithShortcut(action)
            }
        }
    }

    /// Only ever answers the request on screen, not one that came up in its place.
    private func answerWithShortcut(_ action: ApprovalAction) {
        guard !isStandByShown, let request = requestTakingShortcuts,
              agents.openingApproval?.approval?.id == request.approval.id else { return }
        switch action {
        case .allow: agents.decide(request.sessionID, allow: true)
        case .deny: agents.decide(request.sessionID, allow: false)
        case .later: agents.answerLater(request.sessionID)
        case .answerInApp: agents.answerInApp(request.sessionID)
        }
    }

    // MARK: Sleep

    /// Puts the Mac to sleep now, turning Stay Awake off first (it blocks every kind of sleep).
    func sleepNow() {
        closeTransientUI()
        Task {
            if stayAwake.isOn {
                await stayAwake.setOn(false, source: .ui)
                // Still on: the password prompt was cancelled, so don't sleep.
                guard !stayAwake.isOn else { return }
            }
            if await !PMSet.sleepNow() {
                hud.show(HUDMessage(symbol: "exclamationmark.triangle.fill", title: "Sleep", value: "failed", tint: Palette.danger))
            }
        }
    }

    // MARK: Quitting

    func prepareForQuit() async {
        agents.stop()
        traffic.stop()
        for module in modules {
            await module.prepareForQuit()
        }
    }
}

/// The buttons under a request that can have a shortcut.
enum ApprovalAction: String, CaseIterable {
    case allow, deny, later
    case answerInApp = "answer-in-app"

    var title: String { self == .answerInApp ? "Answer in Its App" : rawValue.capitalized }
    var shortcutName: String { "approval-\(rawValue)" }

    /// Claude's questions need an answer picked, so they can only be put off or left to the app.
    func applies(to approval: PendingApproval) -> Bool {
        switch self {
        case .allow, .deny: approval.questions.isEmpty
        case .later, .answerInApp: true
        }
    }
}
