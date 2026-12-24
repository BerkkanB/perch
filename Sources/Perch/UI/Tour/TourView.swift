import SwiftUI

/// The welcome tour's pages. One has you choose how the notch looks, which it shows as you do. Each
/// permission has one, saying what it's for before macOS asks, and every one can be skipped:
/// Settings › Permissions has them all again.
enum TourStep: Int, CaseIterable {
    case welcome, claude, notch, display, awake, standby, updates, done

    var title: String {
        switch self {
        case .welcome: "Welcome to Perch"
        case .claude: "Connect Claude Code"
        case .notch: "Make the notch yours"
        case .display: "Pick its display"
        case .awake: "Stay awake without a password"
        case .standby: "Protect StandBy"
        case .updates: "Hear about new versions"
        case .done: "You're set"
        }
    }

    var text: String {
        switch self {
        case .welcome:
            "Your coding agents, beside the camera. See what each one is doing, answer when it asks, and keep the Mac awake while they work."
        case .claude:
            "Perch adds hooks to Claude Code's settings, so it knows when a session works, finishes or needs you. Your current settings are backed up first."
        case .notch:
            "Look up at the top of the screen: the notch shows what you pick, with sample agents. Blue ones work, orange ones need you."
        case .display:
            "You have more than one. The notch can come along to the one you're using, or stay on one. On a display without a notch, Perch draws it."
        case .awake:
            "Keeping the Mac awake with the lid closed needs an administrator. Allow it once, and Perch may change that one setting without asking for your password again."
        case .standby:
            "StandBy is a full-screen clock with your agents, closed with Touch ID. With Accessibility access it also stops keys and trackpad gestures. When you leave the Mac, still lock it with ⌃⌘Q."
        case .updates:
            "Perch asks GitHub every hour whether a new version is out and downloads it. One click restarts Perch with it; nothing is installed before that."
        case .done:
            "Rest the pointer on the notch, or click Perch's icon in the menu bar, to open it. Claude Code sessions you start from now on show up there."
        }
    }

    var character: AgentCharacter {
        switch self {
        case .welcome: .manager(.working)
        case .claude: .worker
        case .notch: .manager(.waiting)
        case .display: .manager(.working)
        case .awake: .manager(.background)
        case .standby: .manager(.idle)
        case .updates: .manager(.waiting)
        case .done: .manager(.done)
        }
    }
}

@MainActor
@Observable
final class TourModel {
    var step = TourStep.welcome
    let steps: [TourStep]

    /// Without a notch to show it in, or another display to have it on, there's nothing to choose.
    init(hasNotch: Bool, hasSeveralDisplays: Bool) {
        steps = TourStep.allCases.filter { step in
            switch step {
            case .notch: hasNotch
            case .display: hasNotch && hasSeveralDisplays
            default: true
            }
        }
    }

    var next: TourStep? { steps.first { $0.rawValue > step.rawValue } }
    var previous: TourStep? { steps.last { $0.rawValue < step.rawValue } }
}

struct TourView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tour: TourModel
    let onFinish: () -> Void

    static let size = CGSize(width: 540, height: 520)

    var body: some View {
        VStack(spacing: 0) {
            // The choices need the room.
            let isCompact = [.notch, .display].contains(tour.step)
            OwlView(tour.step.character, scale: isCompact ? 2 : 4)
                .id(tour.step)
                .frame(height: isCompact ? 44 : 110)
                .padding(.top, isCompact ? 32 : 44)

            Text(tour.step.title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .padding(.top, 14)

            Text(tour.step.text)
                .font(.system(size: 13.5))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
                .padding(.top, 8)

            // Many Claude Code setups scroll; the rest fits.
            ScrollView {
                VStack(spacing: 8) { rows }
                    .padding(.horizontal, 44)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, 22)

            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? Motion.reduced : Motion.contentIn, value: tour.step)
        .onChange(of: tour.step, initial: true) { _, step in
            if [.notch, .display].contains(step) { app.startShowcase() } else { app.stopShowcase() }
        }
        .task {
            app.agents.claude.refresh()
            app.refreshAll()
            // Neither says when it changes in System Settings.
            while !Task.isCancelled {
                let allowed = InputBlocker.isAllowed
                if allowed != app.inputBlockingAllowed { app.inputBlockingAllowed = allowed }
                await app.notifications.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        switch tour.step {
        case .welcome:
            EmptyView()
        case .done:
            TourRow(
                symbol: "wand.and.stars", title: "Make it yours with Claude", detail: "Paste it there and say what you'd like",
                button: "Copy Prompt", isDone: copiedPrompt
            ) {
                ClaudeSkill.copy(ClaudeSkill.setupPrompt)
                copiedPrompt = true
            }
        case .claude:
            let claude = app.agents.claude
            ForEach(claude.folders, id: \.self) { folder in
                TourRow(
                    symbol: "link", title: claude.folders.count > 1 ? ClaudeConfigs.command(for: folder) : "Claude Code",
                    detail: "Settings in \(ClaudeConfigs.displayName(of: folder))",
                    button: "Connect", isDone: claude.isConnected(folder)
                ) {
                    claude.connect(folder)
                    app.agents.claudeConnectionChanged()
                }
            }
            problem(claude.lastError)
        case .notch:
            NotchChoices()
        case .display:
            DisplayChoices()
        case .awake:
            TourRow(
                symbol: "key.fill", title: "Password-free switching", detail: "macOS asks for your password once",
                button: "Allow…", isDone: app.access.isCurrent, action: allowSwitching
            )
            problem(accessError)
        case .standby:
            TourRow(
                symbol: "accessibility", title: "Accessibility", detail: "Turn Perch on in the list macOS opens",
                button: "Allow…", isDone: app.inputBlockingAllowed, action: InputBlocker.askForAccess
            )
        case .updates:
            TourRow(
                symbol: "bell.badge.fill", title: "Notifications", detail: "Only for new versions of Perch",
                button: app.notifications.access == .denied ? "Settings…" : "Allow…", isDone: app.notifications.access == .allowed
            ) {
                Task { await app.notifications.ask() }
            }
            TourRow(
                symbol: "power", title: "Open at login", detail: "So Perch is there when you start working",
                button: "Turn on", isDone: app.loginItem.isEnabled
            ) {
                app.loginItem.set(true)
            }
            problem(app.loginItem.lastError)
        }
    }

    @State private var accessError: String?
    @State private var copiedPrompt = false

    private func allowSwitching() {
        do {
            try app.access.installRule()
            accessError = nil
        } catch PrivilegeError.cancelled {
            accessError = nil
        } catch {
            accessError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func problem(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Whether everything the page asks for is allowed, so its button says "Continue", not "Skip".
    private var isStepDone: Bool {
        switch tour.step {
        case .welcome, .notch, .display, .done: true
        case .claude: app.agents.claude.isConnected
        case .awake: app.access.isCurrent
        case .standby: app.inputBlockingAllowed
        case .updates: app.notifications.access == .allowed
        }
    }

    private var footer: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(tour.steps, id: \.self) { step in
                    Circle()
                        .fill(step == tour.step ? Ink.primary : Ink.separator)
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \((tour.steps.firstIndex(of: tour.step) ?? 0) + 1) of \(tour.steps.count)")

            HStack {
                if let previous = tour.previous {
                    Button("Back") { tour.step = previous }
                        .buttonStyle(.plain)
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
                Button(tour.step == .welcome ? "Get Started" : tour.step == .done ? "Done" : isStepDone ? "Continue" : "Skip") {
                    if let next = tour.next { tour.step = next } else { onFinish() }
                }
                .buttonStyle(TourButtonStyle(isProminent: isStepDone))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
    }
}

/// The button that goes on. macOS's own prominent style darkens its tint on a dark window, so the
/// orange here is drawn as it is on the notch: the plain color, with black on it.
private struct TourButtonStyle: ButtonStyle {
    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(isProminent ? Color.black : Ink.primary)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(isProminent ? Palette.stayAwake : Ink.chipSelected, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// How the notch looks: the choices you'd otherwise only come across in Settings › Notch.
private struct NotchChoices: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Light under the notch").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Ink.primary)
                NotchLightPicker()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .background(Ink.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // Shorter than in Settings: every segment is as wide as the longest.
            row("Beside the camera") {
                Picker("Agents beside the camera", selection: $prefs.agentDisplay) {
                    Text("Always").tag(AgentDisplay.always)
                    Text("On changes").tag(AgentDisplay.events)
                    Text("Never").tag(AgentDisplay.never)
                }
            }
            row("Shown as") {
                Picker("Shown as", selection: $prefs.agentParts) {
                    Text("Both").tag(AgentParts.both)
                    Text("Character").tag(AgentParts.character)
                    Text("Text").tag(AgentParts.text)
                }
                .disabled(prefs.agentDisplay == .never)
            }
        }
        .onChange(of: prefs.agentDisplay) { app.startShowcase() }
        .onChange(of: prefs.agentParts) { app.startShowcase() }
        .onChange(of: prefs.notchLight) { app.startShowcase() }
    }

    private func row(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Ink.primary)
            Spacer(minLength: 8)
            picker()
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(Ink.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Which display the notch is on, and whether it stays out of full-screen apps there.
private struct DisplayChoices: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var prefs = app.prefs

        VStack(spacing: 8) {
            NotchScreenPicker()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide it over full-screen apps").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Ink.primary)
                    Text("On a display without a notch. An agent's request still opens it.")
                        .font(.system(size: 12)).foregroundStyle(Ink.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Hide it over full-screen apps", isOn: $prefs.notchHidesInFullScreen)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Palette.stayAwake)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(Ink.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// One thing to allow: what it is, and its button, or a tick once it's allowed.
private struct TourRow: View {
    let symbol: String
    let title: String
    let detail: String
    let button: String
    let isDone: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(Ink.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Ink.primary)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.tertiary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if isDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.good)
                    .accessibilityLabel("Allowed")
            } else {
                Button(button, action: action)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Ink.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
