import AppKit
import SwiftUI

/// Borderless, transparent panel above the menu bar, on every Space, that takes the keyboard only
/// to type an answer to an agent.
final class NotchPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// While an agent asks something, clicking a text field in the panel takes the keyboard, with
    /// the app you were in still in front; afterwards it gets the keyboard back.
    var takesText = false {
        didSet {
            guard takesText != oldValue else { return }
            becomesKeyOnlyIfNeeded = true
            if !takesText, isKeyWindow {
                // The only way for a window to hand the keyboard back is to leave the screen.
                orderOut(nil)
                orderFrontRegardless()
            }
        }
    }

    /// Off the screen, whatever asks for it, while StandBy shows.
    var isKeptAway = false {
        didSet {
            guard isKeptAway != oldValue else { return }
            if isKeptAway { orderOut(nil) } else { orderFrontRegardless() }
        }
    }

    override func orderFrontRegardless() {
        if !isKeptAway { super.orderFrontRegardless() }
    }

    // Other clicks work without making the panel key, so the app you're typing in keeps focus.
    override var canBecomeKey: Bool { takesText }
    override var canBecomeMain: Bool { false }
}

/// Invisible view over the closed notch that notices the pointer and clicks.
final class NotchHotZoneView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    /// With how far right of the middle of the notch the click was.
    var onClick: ((CGFloat) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
    override func mouseDown(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil).x - bounds.midX) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Lets the first click on a non-key panel press the button under it.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
