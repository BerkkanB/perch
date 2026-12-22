import AppKit
import Observation
import UserNotifications

/// macOS notifications, used only to say a new version is out. Perch asks for the permission when
/// you press the button for it, never by itself.
@MainActor
@Observable
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    enum Access {
        case unknown, notAsked, allowed, denied
    }

    private(set) var access = Access.unknown
    @ObservationIgnored var onOpenUpdate: () -> Void = {}

    /// Only an app bundle has a notification center; asking for one without (tests, the bare
    /// debug binary) raises an exception.
    @ObservationIgnored private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()

    /// Takes clicks from now on, also on a notification from before Perch was last opened. macOS only
    /// passes on the click that opens Perch if this comes while it launches.
    func start() { _ = center }

    func refresh() async {
        guard let center else { return }
        let status = await center.notificationSettings().authorizationStatus
        let now: Access = switch status {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
        if now != access { access = now }
    }

    /// Shows macOS's prompt, or System Settings once you've said no: macOS asks only once.
    func ask() async {
        await refresh()
        if access == .denied {
            let id = Bundle.main.bundleIdentifier ?? ""
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        do {
            _ = try await center?.requestAuthorization(options: [.alert, .sound])
        } catch {
            debugLog(.setup, "asking for notifications failed", ["error": .error(error)])
        }
        await refresh()
    }

    /// Whether it was handed to macOS.
    func announce(_ update: UpdateChecker.Update, isReady: Bool) async -> Bool {
        await refresh()
        guard access == .allowed, let center else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Perch \(update.version) is \(isReady ? "ready" : "out")"
        content.body = isReady ? "Click to restart Perch with it." : "Click to download it."
        do {
            try await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
            return true
        } catch {
            debugLog(.updates, "notification failed", ["error": .error(error)])
            return false
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { onOpenUpdate() }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
