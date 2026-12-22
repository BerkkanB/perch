import SwiftUI

/// The tabs of the Settings window. Each is a grouped form, like System Settings.
enum SettingsTab: CaseIterable {
    case general, agents, data, standby, shortcuts, stayAwake, permissions

    var title: String {
        switch self {
        case .general: "General"
        case .agents: "Agents"
        case .data: "Data"
        case .standby: "StandBy"
        case .shortcuts: "Shortcuts"
        case .stayAwake: "Stay Awake"
        case .permissions: "Permissions"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .agents: "sparkle"
        case .data: "arrow.up.arrow.down"
        case .standby: "moon.stars"
        case .shortcuts: "command"
        case .stayAwake: "sun.max"
        case .permissions: "lock"
        }
    }

    var height: CGFloat {
        switch self {
        case .general: 580
        case .agents: 272
        case .data: 560
        case .standby: 350
        case .shortcuts: 534
        case .stayAwake: 268
        case .permissions: 250
        }
    }

    @MainActor @ViewBuilder
    var view: some View {
        switch self {
        case .general: GeneralSettings()
        case .agents: AgentSettings()
        case .data: DataSettings()
        case .standby: StandBySettings()
        case .shortcuts: ShortcutSettings()
        case .stayAwake: StayAwakeSettings()
        case .permissions: PermissionSettings()
        }
    }
}

struct SettingsPage<Content: View>: View {
    let tab: SettingsTab
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .frame(width: 500, height: tab.height)
    }
}

// MARK: General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage(tab: .general) {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { app.loginItem.isEnabled },
                    set: { app.loginItem.set($0) }
                ))
                if let error = app.loginItem.lastError {
                    Text(error).font(.callout).foregroundStyle(Palette.danger)
                }
                Toggle("Show time left in the menu bar", isOn: $prefs.menuBarShowsCountdown)
            }

            Section("Notch") {
                Toggle("Show Perch in the notch", isOn: $prefs.notchEnabled)
                Group {
                    Toggle("Open when the pointer rests on the notch", isOn: $prefs.notchExpandsOnHover)
                    Toggle("Show what agents are doing beside the camera", isOn: $prefs.notchShowsAgentActivity)
                    Toggle(isOn: $prefs.notchShowsFullAgentText) {
                        Text("Show agents' full questions and plans")
                        Text("Makes the notch wider, and long text scrolls.")
                    }
                    .disabled(!prefs.notchShowsAgentActivity)
                    Toggle("Show an icon beside the camera while a switch is on", isOn: $prefs.notchShowsBadge)
                    Toggle("Show a brief message when something changes", isOn: $prefs.notchShowsHUD)
                    NotchLightPicker()
                }
                .disabled(!prefs.notchEnabled)
            }

            Section {
                LabeledContent("Version", value: Self.version)
            }
        }
        .onAppear { app.loginItem.refresh() }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}

// MARK: Agents

/// The system's alert sounds, or none. Picking one plays it.
private struct SoundPicker: View {
    let title: String
    @Binding var sound: String

    private static let names = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    var body: some View {
        Picker(title, selection: $sound) {
            Text("None").tag("")
            ForEach(Self.names, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: sound) { _, name in
            if !name.isEmpty { NSSound(named: name)?.play() }
        }
    }
}

struct AgentSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs
        let claude = app.agents.claude

        SettingsPage(tab: .agents) {
            Section {
                ForEach(claude.folders, id: \.self) { folder in
                    ClaudeFolderRow(folder: folder, showsFolder: claude.folders.count > 1)
                }
                if let error = claude.lastError {
                    Text(error).font(.callout).foregroundStyle(Palette.danger)
                }
                if let error = app.agents.serverError {
                    Text(error).font(.callout).foregroundStyle(Palette.danger)
                }
            } header: {
                Text("Coding Agents")
            } footer: {
                Text("Connecting adds hooks and a status line to that folder's settings.json; the previous file is kept in ~/.perch/backups. Sessions started afterwards show up in Perch. Each folder is a separate Claude Code setup, such as a second account run with CLAUDE_CONFIG_DIR.")
            }

            Section {
                Picker("Show agents as", selection: $prefs.agentLook) {
                    ForEach(AgentLook.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }

            Section {
                Toggle(isOn: $prefs.agentApprovalsInNotch) {
                    Text("Ask for approvals in the notch")
                    Text("Otherwise Claude Code asks in its terminal as usual.")
                }
                Toggle(isOn: $prefs.agentApprovalsSkipWhenInFront) {
                    Text("Not while I'm in the agent's app")
                    Text("When its terminal, editor or the Claude app is in front, Claude Code asks there instead.")
                }
                .disabled(!prefs.agentApprovalsInNotch)
                Toggle("Show a message when an agent finishes", isOn: $prefs.agentShowsFinished)
            }

            Section {
                SoundPicker(title: "When an agent needs you", sound: $prefs.agentAskSound)
                SoundPicker(title: "When an agent finishes", sound: $prefs.agentDoneSound)
            } header: {
                Text("Sounds")
            } footer: {
                Text("Finishing is silent while the agent's app is in front.")
            }
        }
        .onAppear { claude.refresh() }
    }
}

/// One Claude Code setup, with a switch to connect it.
private struct ClaudeFolderRow: View {
    @Environment(AppModel.self) private var app
    let folder: URL
    let showsFolder: Bool

    var body: some View {
        let claude = app.agents.claude
        let isConnected = claude.isConnected(folder)
        LabeledContent {
            Button(isConnected ? "Disconnect" : "Connect") {
                if isConnected { claude.disconnect(folder) } else { claude.connect(folder) }
                app.agents.claudeConnectionChanged()
            }
        } label: {
            Text(showsFolder ? "Claude Code · \(ClaudeConfigs.command(for: folder))" : "Claude Code")
            Text(isConnected
                 ? "Connected. Sessions, approvals and usage show in the notch."
                 : showsFolder ? "Not connected. Settings in \(ClaudeConfigs.displayName(of: folder))." : "Not connected.")
        }
    }
}

// MARK: StandBy

struct StandBySettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage(tab: .standby) {
            Section {
                Picker("Open when the Mac is idle for", selection: $prefs.standbyIdleMinutes) {
                    Text("Never").tag(0)
                    ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Toggle(isOn: $prefs.standbyRequiresAuth) {
                    Text("Ask for Touch ID or password to close")
                    Text("Also blocks switching apps and answering agents until it's closed.")
                }
                if prefs.standbyRequiresAuth {
                    BlockInputRow()
                }
                Picker(selection: $prefs.standbyLockAfterMinutes) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                } label: {
                    Text("Hand over to the macOS lock after")
                    Text("Turns the display off so macOS locks as usual. StandBy also closes whenever macOS locks.")
                }
                LabeledContent("Open it now") {
                    Button("Open StandBy") { app.openStandBy() }
                }
            } header: {
                Text("StandBy")
            } footer: {
                Text("A full-screen clock with your agents, Stay Awake and battery. It keeps the display on, so macOS won't lock by itself while it shows; it's a privacy screen, not a replacement for the macOS lock. With Touch ID on it blocks app switching, Force Quit, and the Spotlight and Mission Control shortcuts until it's closed. Siri still answers when you call it, and quitting Perch from Terminal over SSH closes StandBy: lock the Mac (⌃⌘Q) when you leave it; agents keep running.")
            }
        }
    }
}

/// Whether StandBy can stop keys and gestures, which needs Accessibility access. macOS doesn't
/// say when that changes, so it's checked every couple of seconds while this shows.
private struct BlockInputRow: View {
    @State private var isAllowed = InputBlocker.isAllowed

    var body: some View {
        LabeledContent {
            if isAllowed {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Allow…") { InputBlocker.askForAccess() }
            }
        } label: {
            Text("Block keys and trackpad gestures")
            Text("Stops them before macOS sees them while StandBy is locked. Needs Accessibility access.")
        }
        .task {
            while !Task.isCancelled {
                isAllowed = InputBlocker.isAllowed
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: Shortcuts

struct ShortcutSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        SettingsPage(tab: .shortcuts) {
            Section {
                ForEach(app.modules, id: \.id) { module in
                    LabeledContent(module.title) {
                        ShortcutRecorder(name: module.id, fallback: module.defaultShortcut)
                    }
                }
                LabeledContent("Open Perch Menu") {
                    ShortcutRecorder(name: AppModel.menuShortcutName, fallback: nil)
                }
                LabeledContent("Open StandBy") {
                    ShortcutRecorder(name: AppModel.standbyShortcutName, fallback: nil)
                }
            } header: {
                Text("Keyboard Shortcuts")
            } footer: {
                Text("Shortcuts work in every app. While recording, press Esc to cancel or Delete to clear.")
            }

            Section {
                ForEach(ApprovalAction.allCases, id: \.self) { action in
                    LabeledContent(action.title) {
                        ShortcutRecorder(name: action.shortcutName, fallback: nil)
                    }
                }
                if app.hasSameApprovalShortcuts {
                    Text("Each button needs a different shortcut.").font(.callout).foregroundStyle(Palette.danger)
                }
            } header: {
                Text("When an Agent Asks for Approval")
            } footer: {
                Text("These work only while the notch is open for a request, from half a second after it opens.")
            }
        }
    }
}

// MARK: Stay Awake

struct StayAwakeSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage(tab: .stayAwake) {
            Section {
                Toggle(isOn: Binding(
                    get: { prefs.stayAwakeWithAgents },
                    set: { on in Task { await app.stayAwake.setFollowsAgents(on) } }
                )) {
                    Text("Stay awake while agents work")
                    Text("Turns on by itself when any session works, and off once all are done.")
                }
                Group {
                    Toggle(isOn: $prefs.awakeForScripts) {
                        Text("Also for background scripts")
                        Text("Those that come to an end: exports, builds, tests.")
                    }
                    Toggle(isOn: $prefs.awakeForServers) {
                        Text("Also for servers and monitors")
                        Text("They run until you stop them, so the Mac stays awake that long.")
                    }
                    Toggle(isOn: $prefs.awakeForWaiting) {
                        Text("Also while an agent waits for you")
                        Text("To answer later, from another device for example.")
                    }
                    Picker("Sleep again after", selection: $prefs.awakeGraceMinutes) {
                        ForEach([1, 5, 10, 30], id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                    }
                    LabeledContent("Right now") {
                        Text(app.agents.namesAtWork ?? "Nothing to stay awake for")
                            .multilineTextAlignment(.trailing)
                    }
                }
                .disabled(!prefs.stayAwakeWithAgents)
            } header: {
                Text("Agents")
            }
            Section {
                Toggle(isOn: $prefs.batteryGuardEnabled) {
                    Text("When the battery is low")
                    Text("Only while running on battery.")
                }
                Picker("Battery level", selection: $prefs.batteryGuardThreshold) {
                    ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { Text("\($0)%").tag($0) }
                }
                .disabled(!prefs.batteryGuardEnabled)
                Toggle(isOn: $prefs.heatGuardEnabled) {
                    Text("When the Mac gets too hot")
                    Text("For example, closed in a bag.")
                }
            } header: {
                Text("Let the Mac Sleep Again")
            }

            Section {
                Toggle(isOn: $prefs.restoreSleepOnQuit) {
                    Text("Turn sleep back on when Perch quits")
                    Text("Always happens while a timer is running.")
                }
            }
        }
    }
}

// MARK: Permissions

struct PermissionSettings: View {
    @Environment(AppModel.self) private var app
    @State private var error: String?
    @State private var showsRule = false

    var body: some View {
        SettingsPage(tab: .permissions) {
            Section {
                LabeledContent {
                    if app.access.isCurrent {
                        Button("Remove…", role: .destructive) { run { try app.access.removeRule() } }
                    } else {
                        Button(app.access.isInstalled ? "Update…" : "Allow…") { run { try app.access.installRule() } }
                    }
                } label: {
                    Text("Password-free switching")
                    Text(status)
                }

                if let error {
                    Text(error).font(.callout).foregroundStyle(Palette.danger)
                }

                DisclosureGroup("Rule", isExpanded: $showsRule) {
                    Text(app.access.previewRule)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } footer: {
                Text("Stored in \(PrivilegedAccess.rulePath). It lets only your user run only the exact commands listed, without a password.")
            }
        }
        .onAppear { app.access.refresh() }
    }

    private var status: String {
        if app.access.isCurrent { return "On. Perch switches sleep without asking for your password." }
        if app.access.isInstalled { return "Needs an update for the current switches." }
        return "Off. macOS asks for your password each time."
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch PrivilegeError.cancelled {
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
