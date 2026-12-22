import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Stops keys and trackpad gestures before macOS sees them while StandBy holds the Mac, so the
/// shortcuts macOS still has (a dictation or Siri key,
/// Mission Control and Launchpad keys, a swipe between Spaces) go nowhere. Only with
/// Accessibility access; without it StandBy relies on the kiosk options alone.
///
/// Clicks aren't stopped: StandBy's windows cover every screen, above everything, so they land
/// on StandBy. Keys aren't stopped while the password field shows, except shortcuts that could
/// leave StandBy; while it has the keyboard, macOS's secure input hides your password from every
/// tap anyway, this one included.
///
/// If Perch quits or crashes the tap goes with it, and so does StandBy.
@MainActor
final class InputBlocker {
    /// Whether Perch may stop input: Privacy & Security › Accessibility.
    nonisolated static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show the Accessibility prompt, which leads to System Settings.
    ///
    /// After an update the switch there can be on for the previous version and do nothing for
    /// this one, so Perch's own entry is cleared first. No other app's is touched.
    static func askForAccess() {
        if !isAllowed, let id = Bundle.main.bundleIdentifier {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", id]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            if (try? reset.run()) != nil { reset.waitUntilExit() }
        }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    /// Typing goes through, to the password field.
    var passesTyping = false

    #if DEBUG
    /// Events stopped so far, for the StandBy check.
    static var stopped = 0
    /// Every event the tap saw: its type, then → passed on or ✗ stopped.
    static var seen: [String] = []
    #endif
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var onKey: (() -> Void)?

    var isRunning: Bool { tap != nil }

    /// `onKey` runs for a key pressed while typing doesn't go through: it's how StandBy hears
    /// that someone wants to close it.
    func start(onKey: @escaping () -> Void) {
        stop()
        guard Self.isAllowed else {
            debugLog(.standby, "key blocking off: no accessibility access")
            return
        }
        self.onKey = onKey
        passesTyping = false
        let mask = Self.blocked.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1)) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let blocker = Unmanaged<InputBlocker>.fromOpaque(refcon).takeUnretainedValue()
                // The tap is on the main run loop, so this is the main thread.
                let keeps = MainActor.assumeIsolated { blocker.handle(type, event) }
                #if DEBUG
                MainActor.assumeIsolated {
                    if !keeps { InputBlocker.stopped += 1 }
                    InputBlocker.seen.append("\(type.rawValue)\(keeps ? "→" : "✗")")
                }
                #endif
                return keeps ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            debugLog(.standby, "key blocking failed: the tap couldn't be made")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        counts = Counts()
        debugLog(.standby, "key blocking on")
    }

    /// How many of each kind it stopped or let through, written down when it stops. Never which
    /// keys: that would be what you typed.
    private struct Counts {
        var keysStopped = 0, keysPassed = 0, gesturesStopped = 0, specialKeysStopped = 0, reenabled = 0
    }
    private var counts = Counts()

    func stop() {
        if tap != nil {
            debugLog(.standby, "key blocking off", [
                "keys stopped": .number(counts.keysStopped), "keys passed": .number(counts.keysPassed),
                "gestures stopped": .number(counts.gesturesStopped), "special keys stopped": .number(counts.specialKeysStopped),
                "turned back on": .number(counts.reenabled),
            ])
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        onKey = nil
        passesTyping = false
    }

    // MARK: Deciding

    /// Keys, modifiers, the special keys (media, brightness, Siri, dictation, Mission Control),
    /// and trackpad gestures, by their raw event numbers.
    private static let blocked: [UInt32] = [
        CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue,
        14, // NSEvent.EventType.systemDefined
        18, 19, 20, 29, 30, 31, 32, 34, // rotate, begin/end gesture, gesture, magnify, swipe, smart magnify, pressure
    ]

    /// Whether the event goes on to macOS.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; it goes straight back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            counts.reenabled += 1
            return true
        case .keyDown, .keyUp, .flagsChanged:
            if passesTyping, NSApp.isActive, NSApp.keyWindow is StandByWindow {
                let passes = type == .flagsChanged || !Self.leavesStandBy(event)
                if passes { counts.keysPassed += 1 } else { counts.keysStopped += 1 }
                return passes
            }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { onKey?() }
            counts.keysStopped += 1
            return false
        default:
            if type.rawValue == 14 { counts.specialKeysStopped += 1 } else { counts.gesturesStopped += 1 }
            return false
        }
    }

    /// Shortcuts that switch apps or Spaces, open something, or quit, which the password field
    /// doesn't need. Editing ones (⌘A, ⌘C, ⌘V, ⌘X, ⌘Z) still work.
    nonisolated static func leavesStandBy(_ event: CGEvent) -> Bool {
        let flags = event.flags
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if flags.contains(.maskCommand) {
            return ![kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z].contains(key)
        }
        if flags.contains(.maskControl) {
            return [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(key)
        }
        // Function keys open Mission Control, Launchpad and the like when set to.
        return [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20].contains(key)
    }
}
