import Foundation

/// The settings the `perch` command can change, by name, with what each one takes.
///
/// Not among them: what StandBy asks for before it closes, and every permission. An agent can be
/// talked into things by a web page it reads, so what protects you is changed by you, in Settings.
@MainActor
struct SettingsOption {
    let name: String
    let summary: String
    /// What it takes, as shown to whoever sets it.
    let accepts: String
    let get: (Preferences) -> String
    let set: (Preferences, String) throws -> Void

    struct Invalid: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func toggle(_ name: String, _ summary: String, _ path: ReferenceWritableKeyPath<Preferences, Bool>) -> SettingsOption {
        SettingsOption(name: name, summary: summary, accepts: "on, off", get: { $0[keyPath: path] ? "on" : "off" }) { prefs, value in
            switch value.lowercased() {
            case "on", "true", "yes": prefs[keyPath: path] = true
            case "off", "false", "no": prefs[keyPath: path] = false
            default: throw Invalid("\(name) takes on or off, not \"\(value)\".")
            }
        }
    }

    private static func number(_ name: String, _ summary: String, _ allowed: [Int], _ path: ReferenceWritableKeyPath<Preferences, Int>) -> SettingsOption {
        let list = allowed.map(String.init).joined(separator: ", ")
        return SettingsOption(name: name, summary: summary, accepts: list, get: { String($0[keyPath: path]) }) { prefs, value in
            guard let number = Int(value), allowed.contains(number) else { throw Invalid("\(name) takes one of \(list), not \"\(value)\".") }
            prefs[keyPath: path] = number
        }
    }

    private static func choice<T: RawRepresentable & CaseIterable>(
        _ name: String, _ summary: String, _ path: ReferenceWritableKeyPath<Preferences, T>
    ) -> SettingsOption where T.RawValue == String {
        let list = T.allCases.map(\.rawValue).joined(separator: ", ")
        return SettingsOption(name: name, summary: summary, accepts: list, get: { $0[keyPath: path].rawValue }) { prefs, value in
            guard let picked = T(rawValue: value) else { throw Invalid("\(name) takes one of \(list), not \"\(value)\".") }
            prefs[keyPath: path] = picked
        }
    }

    private static func sound(_ name: String, _ summary: String, _ path: ReferenceWritableKeyPath<Preferences, String>) -> SettingsOption {
        let list = (["none"] + SoundNames.all).joined(separator: ", ")
        return SettingsOption(name: name, summary: summary, accepts: list, get: { $0[keyPath: path].isEmpty ? "none" : $0[keyPath: path] }) { prefs, value in
            if value.lowercased() == "none" {
                prefs[keyPath: path] = ""
            } else if let sound = SoundNames.all.first(where: { $0.lowercased() == value.lowercased() }) {
                prefs[keyPath: path] = sound
            } else {
                throw Invalid("\(name) takes one of \(list), not \"\(value)\".")
            }
        }
    }

    static func named(_ name: String) -> SettingsOption? { all.first { $0.name == name } }

    static let all: [SettingsOption] = [
        toggle("notch.enabled", "Show Perch in the notch", \.notchEnabled),
        choice("notch.show-agents", "When agents show beside the camera (events: when one starts, asks or finishes, then hidden again)", \.agentDisplay),
        choice("notch.agent-parts", "What stands for an agent beside the camera: its character, text about it, or both", \.agentParts),
        choice("notch.light", "A light under the closed notch while agents work, with a part for each: blue while it works, orange when it needs you", \.notchLight),
        toggle("notch.session-glow", "In the open notch, a faint glow around each session in the same colors", \.sessionGlow),
        number("notch.event-seconds", "How long something new stays up", [4, 8, 15, 30], \.agentEventSeconds),
        toggle("notch.full-text", "Show agents' full questions and plans in a wider notch, instead of a word or a file name", \.notchShowsFullAgentText),
        SettingsOption(
            name: "notch.width", summary: "Room for text on each side of the camera with notch.full-text on, in points (\(Int(NotchWidth.standard)) is standard)",
            accepts: "\(Int(NotchWidth.range.lowerBound)) to \(Int(NotchWidth.range.upperBound))", get: { String(Int($0.notchWing)) }
        ) { prefs, value in
            guard let width = Double(value), NotchWidth.range.contains(width) else {
                throw Invalid("notch.width takes a number from \(Int(NotchWidth.range.lowerBound)) to \(Int(NotchWidth.range.upperBound)), not \"\(value)\".")
            }
            prefs.notchWing = width.rounded()
        },
        choice("notch.display", "Which display the notch is on: the one the pointer is on, the main one, or the built-in one", \.notchScreen),
        toggle("notch.hide-in-full-screen", "On a display without a notch, hide it while an app there is in full screen; an agent's request still opens it", \.notchHidesInFullScreen),
        toggle("notch.open-on-hover", "Open when the pointer rests on the notch", \.notchExpandsOnHover),
        toggle("notch.readings", "Show storage, memory and network in the open notch, not only when nearly full", \.notchShowsReadings),
        toggle("notch.switch-icon", "Show an icon while a switch such as Stay Awake is on", \.notchShowsBadge),
        toggle("notch.messages", "Show a message when something changes", \.notchShowsHUD),
        toggle("notch.done-message", "Show a message when an agent finishes", \.agentShowsFinished),
        SettingsOption(
            name: "character", summary: "Who stands for your agents", accepts: "owls, dots, or a file name in ~/.perch/characters without .json",
            get: { $0.character }
        ) { prefs, value in
            guard ["owls", "dots"].contains(value) || CharacterLibrary.isName(value) else {
                throw Invalid("character takes owls, dots, or a name of letters, digits, - and _.")
            }
            prefs.character = value
        },
        choice("sessions.sort", "Order of the session list", \.sessionOrder),
        toggle("approvals.in-notch", "Answer permission requests in the notch; off, Claude Code asks in its own window", \.agentApprovalsInNotch),
        toggle("approvals.not-when-in-front", "Leave requests to Claude Code while its window is in front", \.agentApprovalsSkipWhenInFront),
        sound("sounds.needs-you", "Sound when an agent needs you", \.agentAskSound),
        sound("sounds.done", "Sound when an agent finishes", \.agentDoneSound),
        toggle("menu-bar.time-left", "Show the time left next to the menu bar icon", \.menuBarShowsCountdown),
        toggle("stay-awake.scripts", "While following agents, count background scripts", \.awakeForScripts),
        toggle("stay-awake.servers", "While following agents, count servers and monitors", \.awakeForServers),
        toggle("stay-awake.waiting", "While following agents, count those waiting for you", \.awakeForWaiting),
        number("stay-awake.grace-minutes", "Minutes until it turns off after the last agent finishes", [1, 5, 10, 30], \.awakeGraceMinutes),
        toggle("stay-awake.off-when-battery-low", "Turn off when the battery is low", \.batteryGuardEnabled),
        number("stay-awake.battery-percent", "What low means", [5, 10, 15, 20, 25, 30, 40, 50], \.batteryGuardThreshold),
        toggle("stay-awake.off-when-hot", "Turn off when the Mac gets too hot", \.heatGuardEnabled),
        toggle("stay-awake.off-on-quit", "Turn off when Perch quits", \.restoreSleepOnQuit),
        number("standby.idle-minutes", "Open StandBy after this many idle minutes; 0 is never", [0, 2, 5, 10, 15, 30], \.standbyIdleMinutes),
        number("data.daily-limit-mb", "Alert when today's network data passes this; 0 is never", [0, 1000, 2000, 5000, 10000, 20000, 50000], \.dataDailyLimitMB),
        number("data.app-limit-mb", "Alert when one app uses this within 10 minutes; 0 is never", [0, 100, 250, 500, 1000, 2000], \.dataAppLimitMB),
        toggle("updates.check-hourly", "Ask GitHub every hour for a new version and download it; installing takes a click",\.checksForUpdates),
    ]
}

enum SoundNames {
    static let all = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]
}
