import SwiftUI

// The panes. Each has the same shape: a header card with what the pane is about and its main
// control, then short groups with a title. The Notch pane is in NotchSettings.swift, Network Data
// with the rest of the traffic views.

// MARK: General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage {
            Section {
                UpdateHeader()
                Toggle("Auto update", isOn: $prefs.checksForUpdates)
            }

            Section("Startup") {
                Toggle("Open Perch at login", isOn: Binding(
                    get: { app.loginItem.isEnabled },
                    set: { app.loginItem.set($0) }
                ))
                Problem(app.loginItem.lastError)
            }

            Section("Menu Bar") {
                Toggle("Show time left next to the icon", isOn: $prefs.menuBarShowsCountdown)
            }

            Section("Troubleshooting") {
                Toggle(isOn: $prefs.debugLog) {
                    Text("Keep a debug log")
                    Text("What Perch does, never your prompts, files or other apps. It stays on this Mac.")
                }
                LabeledContent("Log file") {
                    HStack {
                        Button("Show in Finder", action: showLog)
                        Button("Delete") { DebugLog.shared.clear() }
                    }
                }
            }
        }
        .onAppear { app.loginItem.refresh() }
    }

    private func showLog() {
        if FileManager.default.fileExists(atPath: DebugLog.file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([DebugLog.file])
        } else {
            NSWorkspace.shared.open(DebugLog.directory.deletingLastPathComponent())
        }
    }
}

/// Perch's icon with how current it is, and the button that goes with that.
private struct UpdateHeader: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let updates = app.updates
        HStack(spacing: 12) {
            PerchMark(size: 40)
                .overlay(alignment: .bottomTrailing) { mark.offset(x: 4, y: 4) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                TimelineView(.everyMinute) { _ in
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 16)
            if updates.status == .checking || updates.isBusy { ProgressView().controlSize(.small) }
            if updates.available != nil {
                Button(updates.button) { updates.proceed() }
                    .buttonStyle(.borderedProminent)
                    .disabled(updates.isBusy)
            } else {
                Button("Check Now") { Task { await updates.check() } }
                    .disabled(updates.status == .checking)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var mark: some View {
        if app.updates.available != nil {
            badge("arrow.down.circle.fill", .blue)
        } else if app.updates.status == .failed {
            badge("exclamationmark.circle.fill", .red)
        } else if app.updates.checkedAt != nil {
            badge("checkmark.circle.fill", .green)
        }
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .font(.system(size: 16))
    }

    private var title: String {
        if let update = app.updates.available { return "Perch \(update.version) is \(app.updates.stage == .ready ? "ready" : "available")" }
        if app.updates.status == .failed { return "Couldn't reach GitHub" }
        return app.updates.checkedAt == nil ? "Perch" : "Perch is up to date"
    }

    private var detail: String {
        if app.updates.available != nil { return app.updates.detail }
        guard let date = app.updates.checkedAt else { return "Version \(app.updates.current)" }
        let ago = Date.now.timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
        return "Version \(app.updates.current) · Checked \(ago)"
    }
}

/// An error under the control it's about; nothing without one.
private struct Problem: View {
    let text: String?
    init(_ text: String?) { self.text = text }

    var body: some View {
        if let text { Text(text).font(.callout).foregroundStyle(Palette.danger) }
    }
}

/// "Allowed" with a tick, or the button to allow it.
private struct AllowControl: View {
    let isAllowed: Bool
    var button = "Allow…"
    let action: () -> Void

    var body: some View {
        if isAllowed {
            HStack(spacing: 5) {
                Text("Allowed").foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        } else {
            Button(button, action: action)
        }
    }
}

// MARK: Agents

struct AgentSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs
        let claude = app.agents.claude

        SettingsPage {
            Section {
                PaneHeader(tab: .agents, text: "Claude Code sessions, what they ask, and what they leave running.") { EmptyView() }
                ForEach(claude.folders, id: \.self) { ClaudeFolderRow(folder: $0) }
                Problem(claude.lastError)
                Problem(app.agents.serverError)
            } footer: {
                Footnote("Connecting adds hooks to that setup's settings.json and keeps a backup. Sessions you start afterwards show up.")
            }

            SetUpWithClaude()

            Section("Session List") {
                Picker(selection: $prefs.sessionOrder) {
                    ForEach(SessionOrder.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Sort by")
                    Text(prefs.sessionOrder.detail)
                }
                SessionOrderPreview(order: prefs.sessionOrder)
            }

            Section("Permission Requests") {
                Toggle(isOn: $prefs.agentApprovalsInNotch) {
                    Text("Answer them in the notch")
                    Text("Otherwise Claude Code asks in its own window.")
                }
                Toggle(isOn: $prefs.agentApprovalsSkipWhenInFront) {
                    Text("Not while that window is in front")
                }
                .disabled(!prefs.agentApprovalsInNotch)
            }

            Section("Sounds") {
                SoundPicker(title: "When an agent needs you", sound: $prefs.agentAskSound)
                SoundPicker(title: "When an agent finishes", sound: $prefs.agentDoneSound)
            }
        }
        .onAppear { claude.refresh() }
    }
}

/// Has Claude change Perch's settings and draw characters, by asking it.
private struct SetUpWithClaude: View {
    @Environment(AppModel.self) private var app
    @State private var isTaught = false
    @State private var error: String?

    private var folders: [URL] { app.agents.claude.folders.filter(app.agents.claude.isConnected) }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { isTaught }, set: teach)) {
                Text("Teach Claude about Perch")
                Text("Adds a skill, so you can just ask: “make Perch's notch narrower”.")
            }
            .disabled(folders.isEmpty)
            Problem(error)
            LabeledContent {
                CopyPromptButton(prompt: ClaudeSkill.setupPrompt)
            } label: {
                Text("Or give it a prompt")
                Text("Claude asks what you'd like, and sets it up.")
            }
        } header: {
            Text("Set Up with Claude")
        } footer: {
            Footnote("Claude can't change what StandBy asks for before it closes, or any permission.")
        }
        .onAppear(perform: refresh)
        .onChange(of: folders) { refresh() }
    }

    private func refresh() {
        isTaught = !folders.isEmpty && folders.allSatisfy(ClaudeSkill.isInstalled)
    }

    private func teach(_ on: Bool) {
        do {
            for folder in folders { try on ? ClaudeSkill.install(in: folder) : ClaudeSkill.remove(from: folder) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }
}

/// One Claude Code setup, with the button to connect it.
private struct ClaudeFolderRow: View {
    @Environment(AppModel.self) private var app
    let folder: URL

    var body: some View {
        let claude = app.agents.claude
        let isConnected = claude.isConnected(folder)
        LabeledContent {
            Button(isConnected ? "Disconnect" : "Connect") {
                if isConnected { claude.disconnect(folder) } else { claude.connect(folder) }
                app.agents.claudeConnectionChanged()
            }
        } label: {
            Text(ClaudeConfigs.displayName(of: folder))
            HStack(spacing: 5) {
                Circle().fill(isConnected ? Color.green : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text(isConnected ? "Connected" : "Not connected")
            }
        }
    }
}

/// The system's alert sounds, or none. Picking one plays it.
private struct SoundPicker: View {
    let title: String
    @Binding var sound: String

    var body: some View {
        Picker(title, selection: $sound) {
            Text("None").tag("")
            ForEach(SoundNames.all, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: sound) { _, name in
            if !name.isEmpty { NSSound(named: name)?.play() }
        }
    }
}

// MARK: StandBy

struct StandBySettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage {
            Section {
                PaneHeader(tab: .standby, text: "A full-screen clock with your agents, for when you're near the Mac.") {
                    Button("Open") { app.openStandBy() }
                }
                StandByPreview(showsOwls: prefs.showsOwls)
            } footer: {
                Footnote("A privacy screen, not a lock. When you leave the Mac, lock it with ⌃⌘Q; agents keep running.")
            }

            Section("Opening") {
                Picker("When the Mac is idle for", selection: $prefs.standbyIdleMinutes) {
                    Text("Never").tag(0)
                    ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                }
            }

            Section("Closing") {
                Toggle(isOn: $prefs.standbyRequiresAuth) {
                    Text("Ask for Touch ID or your password")
                    Text("Also blocks other apps, and answering agents, until it's closed.")
                }
                if prefs.standbyRequiresAuth { BlockInputRow() }
                Picker(selection: $prefs.standbyLockAfterMinutes) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                } label: {
                    Text("Lock the Mac after")
                    Text("Turns the display off, and macOS locks. Not while Stay Awake or Screen On is on.")
                }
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
            AllowControl(isAllowed: isAllowed, action: InputBlocker.askForAccess)
        } label: {
            Text("Accessibility")
            Text("Lets StandBy stop keys and trackpad gestures.")
        }
        .task {
            while !Task.isCancelled {
                isAllowed = InputBlocker.isAllowed
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: Stay Awake

struct StayAwakeSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        SettingsPage {
            Section {
                PaneHeader(tab: .stayAwake, text: "Keeps the Mac awake, even with the lid closed.") {
                    Toggle("Stay Awake", isOn: Binding(
                        get: { app.stayAwake.isOn },
                        set: { on in Task { await app.stayAwake.setOn(on, source: .ui) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                StayAwakePreview(
                    isOnByHand: app.stayAwake.isOn && !app.stayAwake.isOnForAgents,
                    followsAgents: prefs.stayAwakeWithAgents,
                    countsScripts: prefs.awakeForScripts, countsServers: prefs.awakeForServers, countsWaiting: prefs.awakeForWaiting,
                    graceMinutes: prefs.awakeGraceMinutes,
                    lowBattery: prefs.batteryGuardEnabled ? prefs.batteryGuardThreshold : nil,
                    offWhenHot: prefs.heatGuardEnabled, offOnQuit: prefs.restoreSleepOnQuit
                )
            }

            Section("With Agents") {
                Toggle(isOn: Binding(
                    get: { prefs.stayAwakeWithAgents },
                    set: { on in Task { await app.stayAwake.setFollowsAgents(on) } }
                )) {
                    Text("Turn on while agents work")
                    Text(app.agents.namesAtWork.map { "Now: \($0)" } ?? "Nothing works right now.")
                }
                Group {
                    Toggle(isOn: $prefs.awakeForScripts) {
                        Text("Count background scripts")
                        Text("Exports, builds and tests.")
                    }
                    Toggle(isOn: $prefs.awakeForServers) {
                        Text("Count servers and monitors")
                        Text("They run until you stop them.")
                    }
                    Toggle("Count agents that wait for you", isOn: $prefs.awakeForWaiting)
                    Picker("Turn off again after", selection: $prefs.awakeGraceMinutes) {
                        ForEach([1, 5, 10, 30], id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                    }
                }
                .disabled(!prefs.stayAwakeWithAgents)
            }

            Section("Turn Off by Itself") {
                Toggle("When the battery is low", isOn: $prefs.batteryGuardEnabled)
                Picker("Low means", selection: $prefs.batteryGuardThreshold) {
                    ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { Text("\($0)%").tag($0) }
                }
                .disabled(!prefs.batteryGuardEnabled)
                Toggle("When the Mac gets too hot", isOn: $prefs.heatGuardEnabled)
                Toggle("When Perch quits", isOn: $prefs.restoreSleepOnQuit)
            }
        }
    }
}

// MARK: Shortcuts

struct ShortcutSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        SettingsPage {
            Section {
                PaneHeader(tab: .shortcuts, text: "They work in every app. While recording, Esc cancels and Delete clears.") { EmptyView() }
            }

            Section("Switches") {
                ForEach(app.modules, id: \.id) { module in
                    LabeledContent(module.title) {
                        ShortcutRecorder(name: module.id, fallback: module.defaultShortcut)
                    }
                }
            }

            Section("Open") {
                LabeledContent("Perch's menu") {
                    ShortcutRecorder(name: AppModel.menuShortcutName, fallback: nil)
                }
                LabeledContent("StandBy") {
                    ShortcutRecorder(name: AppModel.standbyShortcutName, fallback: nil)
                }
            }

            Section {
                ForEach(ApprovalAction.allCases, id: \.self) { action in
                    LabeledContent(action.title) {
                        ShortcutRecorder(name: action.shortcutName, fallback: nil)
                    }
                }
                Problem(app.hasSameApprovalShortcuts ? "Each button needs a different shortcut." : nil)
            } header: {
                Text("Permission Requests")
            } footer: {
                Footnote("Only while the notch is open for a request, from half a second after it opens.")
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
        SettingsPage {
            Section {
                PaneHeader(tab: .permissions, text: "What Perch may do on this Mac. All of it is optional.") {
                    Button("Open Tour") { app.openTour() }
                }
            }

            Section("macOS") {
                BlockInputRow()
                LabeledContent {
                    AllowControl(
                        isAllowed: app.notifications.access == .allowed,
                        button: app.notifications.access == .denied ? "Open Settings…" : "Allow…"
                    ) {
                        Task { await app.notifications.ask() }
                    }
                } label: {
                    Text("Notifications")
                    Text("Only to say a new version of Perch is out.")
                }
            }

            Section("Administrator") {
                LabeledContent {
                    if app.access.isCurrent {
                        Button("Remove…") { run { try app.access.removeRule() } }
                    } else {
                        Button(app.access.isInstalled ? "Update…" : "Allow…") { run { try app.access.installRule() } }
                    }
                } label: {
                    Text("Stay Awake without a password")
                    Text(status)
                }
                Problem(error)
                DisclosureGroup("What it allows", isExpanded: $showsRule) {
                    Text(app.access.previewRule)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { app.access.refresh() }
        // System Settings doesn't say when it changes.
        .task {
            while !Task.isCancelled {
                await app.notifications.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var status: String {
        if app.access.isCurrent { return "On, for the two commands it needs." }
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
