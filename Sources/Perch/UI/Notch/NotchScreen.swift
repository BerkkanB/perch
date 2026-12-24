import AppKit

/// Which display the notch is on, picked in Settings → General.
enum NotchScreen: String, CaseIterable {
    /// The one the pointer is on.
    case pointer
    /// The one with the menu bar in System Settings → Displays.
    case main
    /// The one with a camera notch, or the main one while the lid is closed.
    case builtIn

    var title: String {
        switch self {
        case .pointer: "The display I'm using"
        case .main: "Main display"
        case .builtIn: "Built-in display"
        }
    }

    /// Whether it puts the notch on the built-in one of two displays, for the pictures of the
    /// choices. `followed` is whether the notch that follows the pointer is there.
    func isOnBuiltIn(followed: Bool, mainIsBuiltIn: Bool) -> Bool {
        switch self {
        case .pointer: followed
        case .main: mainIsBuiltIn
        case .builtIn: true
        }
    }

    /// The display to use, as an index into `frames`, which starts with the main one. `notched` is
    /// the one with a camera notch. Following the pointer, the notch stays on `current` while
    /// `isHeld`, or while the pointer is on none.
    func index(in frames: [CGRect], notched: Int?, pointer: CGPoint, current: CGRect?, isHeld: Bool) -> Int? {
        guard !frames.isEmpty else { return nil }
        switch self {
        case .main: return 0
        case .builtIn: return notched ?? 0
        case .pointer:
            let shown = current.flatMap { frames.firstIndex(of: $0) }
            if isHeld, let shown { return shown }
            // Counts a display's top edge as its own, where the pointer rests on the notch.
            return frames.firstIndex { NSMouseInRect(pointer, $0, false) } ?? shown ?? 0
        }
    }
}
