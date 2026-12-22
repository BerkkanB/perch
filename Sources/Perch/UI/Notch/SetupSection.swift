import SwiftUI

private typealias Layout = NotchModel.List

/// What's left to set up, at the top of the open notch: connecting each Claude Code setup on
/// this Mac, and letting StandBy stop the keyboard. Until it's done or put off, the collapsed
/// notch says so (`SetupWings`).
struct SetupSection: View {
    @Environment(AppModel.self) private var app

    static let headerHeight: CGFloat = 22

    /// The folders it offers: every one while none is connected, else those still to connect.
    @MainActor
    static func folders(app: AppModel) -> [URL] {
        let claude = app.agents.claude
        return claude.isConnected ? claude.folders.filter { !claude.isConnected($0) } : claude.folders
    }

    @MainActor
    static func asksForKeyboard(app: AppModel) -> Bool {
        app.prefs.standbyRequiresAuth && !app.inputBlockingAllowed
    }

    @MainActor
    static func height(app: AppModel) -> CGFloat {
        let rows = folders(app: app).count + (asksForKeyboard(app: app) ? 1 : 0)
        return headerHeight + CGFloat(rows) * (Layout.rowHeight + Layout.rowSpacing) + Layout.moreRowHeight
    }

    var body: some View {
        let claude = app.agents.claude
        let folders = Self.folders(app: app)
        VStack(alignment: .leading, spacing: Layout.rowSpacing) {
            Text("SET UP PERCH")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1)
                .foregroundStyle(Ink.tertiary)
                .frame(height: Self.headerHeight, alignment: .bottom)
                .padding(.horizontal, Layout.rowInset)

            ForEach(folders, id: \.self) { folder in
                SetupRow(
                    symbol: "link",
                    title: claude.folders.count > 1 ? "Connect \(ClaudeConfigs.command(for: folder))" : "Connect Claude Code",
                    detail: "Shows its sessions, questions and approvals here",
                    button: "Connect"
                ) {
                    claude.connect(folder)
                    app.agents.claudeConnectionChanged()
                }
            }
            if Self.asksForKeyboard(app: app) {
                SetupRow(
                    symbol: "lock.shield",
                    title: "Let StandBy block the keyboard",
                    detail: app.lostInputBlocking
                        ? "macOS wants your OK again after an update" : "Accessibility access: stops keys and trackpad gestures while it's locked",
                    button: "Allow…"
                ) {
                    InputBlocker.askForAccess()
                }
            }
            HStack {
                Spacer()
                Button("Not now") { app.prefs.setupPutOff = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.tertiary)
            }
            .frame(height: Layout.moreRowHeight)
            .padding(.horizontal, Layout.rowInset)
        }
        // Accessibility changes in System Settings without telling anyone.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let allowed = InputBlocker.isAllowed
                if allowed != app.inputBlockingAllowed { app.inputBlockingAllowed = allowed }
            }
        }
    }
}

/// "Perch 0.2.0 is ready", in the open notch and the menu bar panel.
struct UpdateRow: View {
    @Environment(AppModel.self) private var app
    let update: UpdateChecker.Update

    var body: some View {
        let updates = app.updates
        SetupRow(
            symbol: updates.stage == .refused ? "exclamationmark.circle.fill" : "arrow.down.circle.fill",
            title: "Perch \(update.version) is \(updates.stage == .ready ? "ready" : "out")",
            detail: updates.detail,
            button: updates.button,
            tint: updates.stage == .refused ? Palette.warning : Palette.good,
            isBusy: updates.isBusy,
            onLater: updates.isBusy ? nil : { updates.putOff() }
        ) {
            // Opens the browser; the rest happens right here.
            let leaves = updates.stage == .refused || !updates.installsItself
            updates.proceed()
            if leaves { app.closeTransientUI() }
        }
    }
}

private struct SetupRow: View {
    let symbol: String
    let title: String
    let detail: String
    let button: String
    var tint = Palette.warning
    var isBusy = false
    var onLater: (() -> Void)?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(title, color: Ink.primary, size: 13)
                MarqueeText(detail, color: Ink.tertiary, size: 11)
            }
            Spacer(minLength: 8)
            if let onLater {
                Button("Later", action: onLater)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.tertiary)
            }
            Button(button, action: action)
                .controlSize(.small)
                .disabled(isBusy)
        }
        .padding(.horizontal, Layout.rowInset)
        .frame(height: Layout.rowHeight)
    }
}

/// The collapsed notch while no agent has anything to show and Perch itself does: "Connect Claude
/// Code" until it's set up, else "Update to 0.2.0".
struct SetupWings: View {
    @Environment(AppModel.self) private var app
    let wing: CGFloat
    let notchWidth: CGFloat

    private var text: String {
        if !app.needsSetup, let update = app.updates.offered { return "Update to \(update.version)" }
        return app.agents.claude.isConnected ? "Finish setting up" : "Connect Claude Code"
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "bird.fill")
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
                .padding(.leading, 14)
                .frame(width: wing, alignment: .leading)
            Spacer(minLength: notchWidth)
            MarqueeText(text, color: app.needsSetup ? Palette.warning : Palette.good, size: 12)
                .padding(.horizontal, 12)
                .frame(width: wing, alignment: .trailing)
        }
        .accessibilityElement()
        .accessibilityLabel("Perch: \(text). Open the notch for it.")
    }
}
