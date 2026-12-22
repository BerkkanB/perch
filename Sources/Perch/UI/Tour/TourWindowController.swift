import AppKit
import SwiftUI

/// The welcome tour's window: opens by itself the first time Perch runs, and again from
/// Settings › Permissions.
@MainActor
final class TourWindowController: NSObject, NSWindowDelegate {
    private let app: AppModel
    private(set) var window: NSWindow?

    init(app: AppModel) {
        self.app = app
    }

    /// However it closes, its page goes too: it checks the permissions every second.
    func windowWillClose(_ notification: Notification) {
        (notification.object as? NSWindow)?.contentView = nil
        window = nil
        app.stopShowcase()
    }

    /// `onScreen: false` puts it far off screen, for snapshots.
    func show(step: TourStep = .welcome, onScreen: Bool = true) {
        window?.close()
        let tour = TourModel(hasNotch: app.prefs.notchEnabled && NSScreen.screens.contains { NotchGeometry(screen: $0).hasNotch })
        tour.step = step
        let view = TourView(tour: tour) { [weak self] in self?.finish() }.environment(app)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: TourView.size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.contentView = NSHostingView(rootView: view)
        window.title = "Welcome to Perch"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        guard onScreen else {
            window.orderFrontOffScreen()
            return
        }
        // Perch has just been opened, so it may come to the front.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        debugLog(.setup, "tour opened")
    }

    private func finish() {
        debugLog(.setup, "tour finished", [
            "claude": .flag(app.agents.claude.isConnected), "password-free": .flag(app.access.isCurrent),
            "accessibility": .flag(app.inputBlockingAllowed), "notifications": .flag(app.notifications.access == .allowed),
        ])
        // You saw what's optional and chose; only a missing Claude Code is worth another word.
        if app.agents.claude.isConnected { app.prefs.setupPutOff = true }
        window?.close()
    }
}
