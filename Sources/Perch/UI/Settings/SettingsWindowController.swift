import AppKit
import SwiftUI

/// The Settings window, laid out like System Settings: panes in a sidebar with a search field,
/// each a grouped form.
@MainActor
final class SettingsWindowController {
    private let app: AppModel
    private(set) var window: NSWindow?
    private let navigation = SettingsNavigation()

    init(app: AppModel) {
        self.app = app
    }

    /// `onScreen: false` puts it far off screen, for snapshots.
    func show(tab: SettingsTab? = nil, onScreen: Bool = true) {
        let window = window ?? makeWindow()
        self.window = window
        if let tab { navigation.go(to: tab) }
        guard onScreen else {
            window.orderFrontOffScreen()
            return
        }
        window.setFrameAutosaveName("SettingsWindow")
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private static let width: CGFloat = 760

    private func makeWindow() -> NSWindow {
        let root = NSHostingController(rootView: SettingsRoot(navigation: navigation).environment(app))
        // The title, the back and forward buttons and the search field go to the window's toolbar.
        root.sceneBridgingOptions = .all
        // The window's size is its own: no pane changes it.
        root.sizingOptions = []

        let window = NSWindow(contentViewController: root)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        // The pane's own title only arrives with the first change of pane.
        window.title = navigation.tab.title
        // Taller or shorter, but never wider, like System Settings.
        window.contentMinSize = NSSize(width: Self.width, height: 520)
        window.contentMaxSize = NSSize(width: Self.width, height: .greatestFiniteMagnitude)
        window.setContentSize(NSSize(width: Self.width, height: 640))
        window.center()
        return window
    }
}

extension NSWindow {
    /// Shows the window where nobody sees it, so snapshots don't get in your way. A titled window
    /// is pulled back onto the screen as it comes up, so it's moved after that, unseen.
    func orderFrontOffScreen() {
        alphaValue = 0
        orderFrontRegardless()
        setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        alphaValue = 1
    }
}
