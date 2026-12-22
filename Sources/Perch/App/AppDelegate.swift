import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var statusItem: StatusItemController?
    private var notch: NotchController?
    private var settings: SettingsWindowController?
    private var standby: StandByController?
    private var tour: TourWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if activateExistingInstance() {
            NSApp.terminate(nil)
            return
        }

        let model = AppModel()
        DebugLog.shared.isEnabled = model.prefs.debugLog
        let info = Bundle.main.infoDictionary ?? [:]
        let system = ProcessInfo.processInfo.operatingSystemVersion
        debugLog(.app, "launched", [
            "version": .version(info["CFBundleShortVersionString"] as? String),
            "build": .number(Int(info["CFBundleVersion"] as? String ?? "") ?? 0),
            "macOS": .number(system.majorVersion), "minor": .number(system.minorVersion),
            "screens": .number(NSScreen.screens.count),
        ])
        let statusItem = StatusItemController(app: model)
        let notch = NotchController(app: model)
        let settings = SettingsWindowController(app: model)
        let standby = StandByController(app: model)
        let tour = TourWindowController(app: model)

        model.openTour = { [weak tour, weak notch, weak statusItem] in
            notch?.collapse()
            statusItem?.closePanel()
            tour?.show()
        }
        model.openSettings = { [weak settings, weak notch, weak statusItem] in
            notch?.collapse()
            statusItem?.closePanel()
            settings?.show()
        }
        model.openSettingsTab = { [weak settings, weak notch, weak statusItem] tab in
            notch?.collapse()
            statusItem?.closePanel()
            settings?.show(tab: tab)
        }
        model.toggleMenu = { [weak statusItem, weak model] in
            if model?.isStandByShown != true { statusItem?.togglePanel() }
        }
        model.openStandBy = { [weak standby, weak notch, weak statusItem] in
            notch?.collapse()
            statusItem?.closePanel()
            standby?.show()
        }
        model.closeTransientUI = { [weak notch, weak statusItem] in
            notch?.collapse()
            statusItem?.closePanel()
        }

        // New here, or coming from 0.2.0 and before, which had no tour and didn't note its version.
        // Asked before `start()`, which does.
        let showsTour = model.prefs.lastVersion == nil && !CommandLine.arguments.contains("--snapshot")
        model.start()
        notch.start()
        standby.start()

        self.model = model
        self.statusItem = statusItem
        self.notch = notch
        self.settings = settings
        self.standby = standby
        self.tour = tour
        if !CommandLine.arguments.contains("--snapshot") { quitWhenTerminated() }

        if showsTour {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak tour] in tour?.show() }
        }

        DemoMode.apply(arguments: CommandLine.arguments, model: model, notch: notch, statusItem: statusItem, settings: settings, standby: standby, tour: tour)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task {
            await model.prepareForQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var terminateSignal: DispatchSourceSignal?

    /// `kill` and `pkill` (which `make install` and `make uninstall` use) end the process at once by
    /// default. A timer or your agents may be what keeps the Mac awake, with nothing left to end it
    /// then. Quit instead, which does.
    private func quitWhenTerminated() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // From the run loop, not from here: quitting waits for work on the main queue.
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        source.resume()
        terminateSignal = source
    }

    /// Only one Perch at a time: two would fight over the notch and the shortcuts.
    private func activateExistingInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0 != NSRunningApplication.current }
        guard let existing = others.first else { return false }
        existing.activate()
        return true
    }
}
