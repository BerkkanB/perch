import AppKit
import Observation
import OSLog

/// Which apps use the network, sampled every 30 s, with a 30-day history and alerts for the
/// daily limit and for apps that use a lot at once. Saved to
/// ~/Library/Application Support/Perch/traffic.json.
@MainActor
@Observable
final class TrafficMonitor {
    private(set) var log = TrafficLog()
    /// Today's apps listed under the Network tile.
    var showsApps = false

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let system: SystemMonitor
    @ObservationIgnored private let hud: HUDCenter
    @ObservationIgnored private var alerts = DataAlerts()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let logger = Logger(subsystem: "com.berkkanbutun.perch", category: "traffic")

    static let interval: Duration = .seconds(30)

    private struct Saved: Codable {
        var log: TrafficLog
        var alerts: DataAlerts
    }

    init(prefs: Preferences, system: SystemMonitor, hud: HUDCenter, fileURL: URL = TrafficMonitor.defaultFileURL) {
        self.prefs = prefs
        self.system = system
        self.hud = hud
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            log = saved.log
            alerts = saved.alerts
        }
    }

    nonisolated static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch", isDirectory: true)
            .appendingPathComponent("traffic.json")
    }

    var today: DayTraffic? { log.today() }

    func start() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        save()
    }

    private func sample() async {
        let (samples, identities) = await Task.detached(priority: .utility) {
            let samples = ProcessTraffic.read()
            let identities = Dictionary(samples.map { ($0.key, ProcessTraffic.identify($0)) }, uniquingKeysWith: { first, _ in first })
            return (samples, identities)
        }.value
        guard !samples.isEmpty else { return }

        let now = Date.now
        let used = log.record(samples, identify: { identities[$0.key] ?? ProcessTraffic.identify($0) }, boot: NetworkCounters.bootTime(), now: now)
        if let total = system.dataUsage {
            log.setTotals(total, now: now)
        }

        let raised = alerts.check(
            todayTotal: system.dataUsage?.total ?? 0,
            sample: used,
            dailyLimit: Int64(prefs.dataDailyLimitMB) * 1_000_000,
            appLimit: Int64(prefs.dataAppLimitMB) * 1_000_000,
            now: now
        )
        for alert in raised { show(alert) }
        save()
    }

    private func show(_ alert: DataAlert) {
        switch alert {
        case let .dailyLimit(total, _):
            logger.info("daily data limit passed")
            hud.show(HUDMessage(symbol: "exclamationmark.triangle.fill", title: "Data today", value: ByteFormat.data(total), tint: Palette.warning), for: 6)
        case let .app(name, bytes):
            logger.info("an app used a lot of data")
            hud.show(HUDMessage(symbol: "arrow.up.arrow.down", title: name, value: ByteFormat.data(bytes), tint: Palette.warning), for: 6)
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(log: log, alerts: alerts)) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("couldn't save traffic: \(error.localizedDescription, privacy: .public)")
        }
    }

    #if DEBUG
    /// For snapshots: a made-up day of traffic.
    func setPreview(_ log: TrafficLog, showsApps: Bool) {
        pollTask?.cancel()
        self.log = log
        self.showsApps = showsApps
    }
    #endif
}
