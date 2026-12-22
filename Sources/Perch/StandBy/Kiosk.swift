import AppKit
import Carbon.HIToolbox

/// Holds the Mac for StandBy like a kiosk: no app switching, Force
/// Quit, logging out, Dock or menu bar, and no system shortcuts (Spotlight, Mission Control,
/// screenshots), except Universal Access ones, so VoiceOver still works.
///
/// The presentation options only hold while Perch is the active app, so `reassert` brings it
/// back to the front. Perch stays an app without a Dock icon: making it a regular one took
/// StandBy's windows off the screen.
///
/// The set of options is one macOS accepts: every disable option and hiding the menu bar need
/// the Dock hidden too, and a set it refuses raises an exception that can't be caught.
@MainActor
final class Kiosk {
    private static let options: NSApplication.PresentationOptions = [
        .hideDock, .hideMenuBar,
        .disableProcessSwitching, .disableForceQuit, .disableSessionTermination,
        .disableHideApplication, .disableAppleMenu,
    ]

    #if DEBUG
    static var testOptions: NSApplication.PresentationOptions { options }
    #endif

    private var hotKeyMode: UnsafeMutableRawPointer?
    private(set) var isEngaged = false

    func engage() {
        guard !isEngaged else { return }
        isEngaged = true
        hotKeyMode = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabledExceptUniversalAccess))
        reassert()
        debugLog(.standby, "kiosk on", [
            "shortcuts off": .flag(hotKeyMode != nil), "active": .flag(NSApp.isActive),
            "options took": .flag(NSApp.currentSystemPresentationOptions.contains(.disableProcessSwitching)),
        ])
    }

    /// Back to the front with the options on, which lapse whenever another app gets there.
    func reassert() {
        guard isEngaged else { return }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        NSApp.presentationOptions = Self.options
    }

    func disengage() {
        guard isEngaged else { return }
        isEngaged = false
        debugLog(.standby, "kiosk off")
        NSApp.presentationOptions = []
        if let hotKeyMode { PopSymbolicHotKeyMode(hotKeyMode) }
        hotKeyMode = nil
    }
}
