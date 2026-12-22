import AppKit
import Observation

/// Asks GitHub once an hour whether a newer Perch is out. The request says nothing about you or
/// this Mac: no version, no identifier, no cookies. An unchanged answer costs a 304.
///
/// A new version is downloaded and checked in the background (see `UpdateInstaller`), and waits
/// for your click to restart with it. Where Perch can't replace itself, you get the disk image.
@MainActor
@Observable
final class UpdateChecker {
    struct Update: Equatable, Sendable {
        var version: String
        /// The disk image, or the release's page when it has none.
        var download: URL
        /// The disk image's checksum as GitHub publishes it. Without one Perch doesn't install it.
        var sha256: String?
    }

    enum Status: Equatable {
        case unknown, checking, upToDate, failed
    }

    /// How far the new version is.
    enum Stage: Equatable {
        case waiting, downloading, ready, restarting
        /// The download broke off; it's tried again with the next check.
        case brokeOff
        /// It isn't what it should be, or couldn't be put in place.
        case refused
    }

    nonisolated static let feed = URL(string: "https://api.github.com/repos/BerkkanB/perch/releases/latest")!
    /// Links in the answer are only followed under here.
    nonisolated static let releases = "https://github.com/BerkkanB/perch/releases/"
    nonisolated static let interval: TimeInterval = 60 * 60

    /// The newer version that's out, whether or not you put it off.
    private(set) var available: Update?
    private(set) var status = Status.unknown
    private(set) var stage = Stage.waiting
    /// When GitHub last answered.
    private(set) var checkedAt: Date?

    /// The one to tell you about: not after "Later", until the version after it.
    var offered: Update? {
        guard prefs.checksForUpdates, let available, available.version != prefs.putOffUpdate else { return nil }
        return available
    }

    /// Whether Perch can put the new version in place itself.
    var installsItself: Bool {
        available?.sha256 != nil && Bundle.main.bundleIdentifier != nil && UpdateInstaller.canReplace(app)
    }

    /// The button for the new version, and the line that goes with it.
    var button: String {
        switch stage {
        case .waiting: installsItself ? "Update" : "Download"
        case .downloading: "Downloading…"
        case .ready: "Restart to Update"
        case .restarting: "Restarting…"
        case .brokeOff: "Try Again"
        case .refused: "Open GitHub"
        }
    }

    var detail: String {
        switch stage {
        case .waiting: installsItself ? "Perch downloads it, then restarts with it" : "Download it, quit Perch, then drag it to Applications"
        case .downloading: "It's ready in a moment"
        case .ready: "Downloaded and checked"
        case .restarting: "Perch is back in a few seconds"
        case .brokeOff: "The download didn't finish"
        case .refused: "Perch couldn't install it. Get it from its page."
        }
    }

    var isBusy: Bool { stage == .downloading || stage == .restarting }

    /// Whether the closed notch says so: only once there's something to click.
    var showsBadge: Bool { offered != nil && !isBusy && stage != .brokeOff }

    @ObservationIgnored let current: String
    @ObservationIgnored private let app = Bundle.main.bundleURL
    /// The checked version to restart with.
    @ObservationIgnored private var prepared: URL?
    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let notifications: Notifications
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var etag: String?
    @ObservationIgnored private let session: URLSession
    /// While StandBy covers the screens. Quitting would open them without Touch ID or your
    /// password, so Perch doesn't restart then, however it's asked to.
    @ObservationIgnored var isStandByShown: () -> Bool = { false }

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return configuration
    }

    init(prefs: Preferences, notifications: Notifications, current: String? = nil, session: URLSession? = nil) {
        self.prefs = prefs
        self.notifications = notifications
        self.session = session ?? URLSession(configuration: Self.configuration)
        self.current = current ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Whether this is the first launch of a newer version than the last one.
    func isFirstLaunchOfUpdate() -> Bool {
        defer { prefs.lastVersion = current }
        return prefs.lastVersion.map { Self.isNewer(current, than: $0) } ?? false
    }

    func start() {
        notifications.onOpenUpdate = { [weak self] in Task { await self?.proceedFromNotification() } }
        notifications.start()
        Task.detached(priority: .utility) { await UpdateInstaller.clear() }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfWanted() }
        }
        timer.tolerance = 5 * 60
        self.timer = timer
        // Not in the way of starting up.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.checkIfWanted()
        }
    }

    private func checkIfWanted() {
        guard prefs.checksForUpdates else { return }
        Task { await check() }
    }

    func check() async {
        guard status != .checking else { return }
        status = .checking

        var request = URLRequest(url: Self.feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub refuses requests without one; the default would name the version and the system.
        request.setValue("Perch", forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            switch http?.statusCode {
            case 200:
                await found(Self.update(from: data, newerThan: current), etag: http?.value(forHTTPHeaderField: "ETag"))
            case 304:
                status = .upToDate
                checkedAt = .now
                debugLog(.updates, "checked", ["unchanged": .flag(true)])
                await getReady()
            default:
                status = .failed
                debugLog(.updates, "check refused", ["code": .number(http?.statusCode ?? 0)])
            }
        } catch {
            status = .failed
            debugLog(.updates, "check failed", ["error": .error(error)])
        }
    }

    private func found(_ update: Update?, etag: String?) async {
        // One that's being put in place, or fetched, isn't swapped for another meanwhile.
        if !isBusy, update != available {
            available = update
            prepared = nil
            stage = .waiting
        }
        // Only an answer that was taken over counts as known; the next check asks for others again.
        if update == available { self.etag = etag }
        checkedAt = .now
        status = .upToDate
        debugLog(.updates, "checked", ["newer": .version(update?.version), "current": .version(current)])
        await getReady()
    }

    /// Fetches the version on offer, then tells you once it only takes a click.
    private func getReady() async {
        guard offered != nil else { return }
        // macOS may clear Caches while it waits there.
        if stage == .ready, let prepared, !FileManager.default.fileExists(atPath: prepared.path) { dropPrepared() }
        if installsItself, stage == .waiting || stage == .brokeOff { await fetch() }
        // You'll hear about it when the download gets through.
        guard stage != .brokeOff, stage != .downloading, let offered, prefs.notifiedUpdate != offered.version else { return }
        if await notifications.announce(offered, isReady: stage == .ready) { prefs.notifiedUpdate = offered.version }
    }

    private func dropPrepared() {
        prepared = nil
        stage = .waiting
        debugLog(.updates, "download gone")
    }

    private func fetch() async {
        guard let available, let id = Bundle.main.bundleIdentifier, !isBusy else { return }
        stage = .downloading
        do {
            prepared = try await UpdateInstaller.prepare(available, bundleID: id, session: session)
            stage = .ready
            debugLog(.updates, "ready", ["version": .version(available.version)])
        } catch let problem as UpdateInstaller.Problem {
            stage = .refused
            debugLog(.updates, "download refused", ["why": .state(problem)])
        } catch {
            stage = .brokeOff
            debugLog(.updates, "download failed", ["error": .error(error)])
        }
    }

    /// The next step to the new version, whichever that is: what its button does.
    func proceed() {
        guard let available else { return }
        // Its notification can be opened without seeing the screen, with VoiceOver say.
        guard !isStandByShown() else {
            debugLog(.updates, "not during standby")
            return
        }
        switch stage {
        case .downloading, .restarting:
            break
        case .ready:
            restart()
        case .waiting where !installsItself:
            debugLog(.updates, "download opened")
            NSWorkspace.shared.open(available.download)
        case .waiting, .brokeOff:
            Task { await fetch() }
        case .refused:
            // Not the disk image: it may be what was wrong.
            NSWorkspace.shared.open(URL(string: Self.releases)!)
        }
    }

    /// The notification stays when Perch quits, and a click on it may be what opened Perch again. The
    /// version then has to be found and fetched once more before the click can do what it says.
    func proceedFromNotification() async {
        debugLog(.updates, "notification opened", ["known": .flag(available != nil)])
        if available == nil { await check() }
        // Someone else's check, or the download, may be under way.
        while status == .checking || stage == .downloading { try? await Task.sleep(for: .milliseconds(100)) }
        proceed()
    }

    /// Puts the new version in place and opens it.
    private func restart() {
        guard let prepared, let available, let id = Bundle.main.bundleIdentifier else { return }
        stage = .restarting
        let app = app
        Task {
            // It has been lying around since it was checked. What's wrong with it now isn't wrong
            // with the release, so a new download may do.
            let isIntact = await Task.detached {
                (try? UpdateInstaller.check(prepared, version: available.version, bundleID: id)) != nil
            }.value
            guard isIntact else {
                dropPrepared()
                await fetch()
                return
            }
            do {
                try await Task.detached { try UpdateInstaller.replace(app, with: prepared) }.value
                // StandBy may have come up in the meantime.
                while isStandByShown() { try await Task.sleep(for: .seconds(1)) }
                try UpdateInstaller.reopenAfterQuitting(app)
                debugLog(.updates, "restarting", ["version": .version(available.version)])
                // From the run loop, not from here: quitting waits for work on the main actor,
                // which couldn't start while this task holds it.
                RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            } catch {
                stage = .refused
                debugLog(.updates, "restart failed", ["why": .state(error as? UpdateInstaller.Problem)])
            }
        }
    }

    func putOff() {
        prefs.putOffUpdate = available?.version
    }

    #if DEBUG
    func simulate(_ update: Update?, stage: Stage = .waiting) {
        available = update
        self.stage = stage
    }
    #endif

    // MARK: Reading the answer (pure, so it can be tested)

    /// The release in GitHub's answer, if it's a finished one newer than `current`.
    nonisolated static func update(from data: Data, newerThan current: String) -> Update? {
        guard let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              release["draft"] as? Bool != true, release["prerelease"] as? Bool != true,
              let tag = release["tag_name"] as? String
        else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard isNewer(version, than: current) else { return nil }

        for asset in release["assets"] as? [[String: Any]] ?? [] {
            guard let link = asset["browser_download_url"] as? String, link.hasSuffix(".dmg"), link.hasPrefix(releases),
                  let url = URL(string: link)
            else { continue }
            return Update(version: version, download: url, sha256: sha256(from: asset["digest"] as? String))
        }
        guard let page = release["html_url"] as? String, page.hasPrefix(releases), let url = URL(string: page) else { return nil }
        return Update(version: version, download: url)
    }

    /// The checksum in "sha256:7100…", nil unless it's a whole one.
    nonisolated static func sha256(from digest: String?) -> String? {
        guard let digest, digest.hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count).lowercased()
        return hex.count == 64 && hex.allSatisfy { "0123456789abcdef".contains($0) } ? hex : nil
    }

    /// Compares by number, so 0.10 is newer than 0.9. Anything that isn't numbers and dots isn't
    /// a version, and never newer.
    nonisolated static func isNewer(_ version: String, than current: String) -> Bool {
        func numbers(_ text: String) -> [Int]? {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }
        }
        guard let new = numbers(version), let old = numbers(current) else { return false }
        for index in 0..<max(new.count, old.count) {
            let (a, b) = (index < new.count ? new[index] : 0, index < old.count ? old[index] : 0)
            if a != b { return a > b }
        }
        return false
    }
}
