import Darwin
import Foundation

/// What one app sent and received.
struct AppUsage: Codable, Equatable, Identifiable {
    /// The app's bundle id, or "process:<name>" for a process outside an app.
    var id: String
    var name: String
    /// The app's bundle, for its icon.
    var path: String?
    var received: Int64 = 0
    var sent: Int64 = 0

    var total: Int64 { received + sent }
}

/// One day's traffic: the total from the network interfaces, and what each app used.
struct DayTraffic: Codable, Equatable, Identifiable {
    /// Midnight of the day.
    var day: Date
    var received: Int64 = 0
    var sent: Int64 = 0
    var apps: [String: AppUsage] = [:]

    var id: Date { day }
    var total: Int64 { received + sent }

    /// Most traffic first.
    var rankedApps: [AppUsage] {
        apps.values.sorted { $0.total != $1.total ? $0.total > $1.total : $0.name < $1.name }
    }
}

/// A process's traffic as `nettop` reports it: everything since the process started.
struct ProcessSample: Equatable {
    var pid: Int32
    var name: String
    var received: UInt64
    var sent: UInt64

    /// A pid with its name, so a reused pid reads as a new process.
    var key: String { "\(pid):\(name)" }
}

/// The app a process belongs to.
struct AppIdentity: Equatable {
    var id: String
    var name: String
    var path: String?
}

/// Per-app traffic for the last 30 days, built from samples of every process's counters.
///
/// A process's counters only grow while it runs, so each sample adds what grew since the one
/// before. A process missing from the previous sample started since, so all it counted is new.
/// The counters last read are saved too, so traffic while Perch wasn't running still counts for
/// the processes that kept running.
struct TrafficLog: Codable, Equatable {
    static let keptDays = 30

    /// Oldest first.
    private(set) var days: [DayTraffic] = []
    private var last: [String: DataUsageCounter.Counters] = [:]
    private var boot: Date?
    private var hasSampled = false

    init() {}

    #if DEBUG
    init(previewDays: [DayTraffic]) {
        days = previewDays.sorted { $0.day < $1.day }
    }
    #endif

    /// Adds each process's traffic since the last sample to today's apps, and returns what each
    /// app used in this sample, by app id.
    @discardableResult
    mutating func record(
        _ samples: [ProcessSample],
        identify: (ProcessSample) -> AppIdentity,
        boot: Date?,
        now: Date,
        calendar: Calendar = .current
    ) -> [String: AppUsage] {
        let restarted = if let boot, let previousBoot = self.boot { abs(boot.timeIntervalSince(previousBoot)) > 60 } else { false }
        var used: [String: AppUsage] = [:]

        for sample in samples {
            let previous: DataUsageCounter.Counters
            if restarted {
                previous = .init(received: 0, sent: 0)
            } else if let known = last[sample.key] {
                previous = known
            } else if hasSampled {
                previous = .init(received: 0, sent: 0)
            } else {
                continue
            }
            let received = Self.delta(sample.received, since: previous.received)
            let sent = Self.delta(sample.sent, since: previous.sent)
            guard received > 0 || sent > 0 else { continue }

            let app = identify(sample)
            var usage = used[app.id] ?? AppUsage(id: app.id, name: app.name, path: app.path)
            usage.received += received
            usage.sent += sent
            used[app.id] = usage
        }

        if !used.isEmpty {
            let index = dayIndex(for: now, calendar: calendar)
            for (id, usage) in used {
                var entry = days[index].apps[id] ?? AppUsage(id: id, name: usage.name, path: usage.path)
                entry.name = usage.name
                entry.path = usage.path ?? entry.path
                entry.received += usage.received
                entry.sent += usage.sent
                days[index].apps[id] = entry
            }
        }

        last = Dictionary(samples.map { ($0.key, .init(received: $0.received, sent: $0.sent)) }, uniquingKeysWith: { $1 })
        self.boot = boot ?? self.boot
        hasSampled = true
        return used
    }

    /// Keeps today's total, read from the network interfaces, with today's apps.
    mutating func setTotals(_ reading: DataUsageReading, now: Date, calendar: Calendar = .current) {
        let index = dayIndex(for: now, calendar: calendar)
        days[index].received = reading.received
        days[index].sent = reading.sent
    }

    func today(now: Date = .now, calendar: Calendar = .current) -> DayTraffic? {
        days.last.flatMap { $0.day == calendar.startOfDay(for: now) ? $0 : nil }
    }

    /// The day before today first.
    func pastDays(now: Date = .now, calendar: Calendar = .current) -> [DayTraffic] {
        let today = calendar.startOfDay(for: now)
        return days.filter { $0.day < today }.reversed()
    }

    /// Today's entry, made (and the oldest dropped) when the day starts.
    private mutating func dayIndex(for now: Date, calendar: Calendar) -> Int {
        let today = calendar.startOfDay(for: now)
        if let index = days.lastIndex(where: { $0.day == today }) { return index }
        days.append(DayTraffic(day: today))
        days.sort { $0.day < $1.day }
        if let cutoff = calendar.date(byAdding: .day, value: -(Self.keptDays - 1), to: today) {
            days.removeAll { $0.day < cutoff }
        }
        return days.lastIndex { $0.day == today } ?? days.count - 1
    }

    private static func delta(_ current: UInt64, since previous: UInt64) -> Int64 {
        Int64(clamping: current >= previous ? current - previous : current)
    }
}

/// Reads per-process traffic with `nettop`, which needs no special permission.
enum ProcessTraffic {
    /// Every process's traffic over the network (not loopback). Takes about a quarter second.
    nonisolated static func read() -> [ProcessSample] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-x", "-n", "-t", "external", "-J", "bytes_in,bytes_out"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Lines like "Slack Helper.885,125637,43152," after a header.
    nonisolated static func parse(_ text: String) -> [ProcessSample] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var fields = line.split(separator: ",", omittingEmptySubsequences: false)
            if fields.last?.isEmpty == true { fields.removeLast() }
            guard fields.count >= 3,
                  let received = UInt64(fields[fields.count - 2]),
                  let sent = UInt64(fields[fields.count - 1])
            else { return nil }
            let label = fields.dropLast(2).joined(separator: ",")
            guard let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]) else { return nil }
            return ProcessSample(pid: pid, name: String(label[..<dot]), received: received, sent: sent)
        }
    }

    /// The app a process belongs to: the outermost .app around its executable, so helpers count
    /// for their app. Other processes keep their own name, with a plainer one for a few of macOS's.
    nonisolated static func identify(_ sample: ProcessSample) -> AppIdentity {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(sample.pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : nil

        if let path, let range = path.range(of: ".app/") {
            let appPath = String(path[..<range.lowerBound]) + ".app"
            let bundle = Bundle(path: appPath)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
            return AppIdentity(id: bundle?.bundleIdentifier ?? appPath, name: name, path: appPath)
        }

        // nettop cuts names at 15 characters; the executable's own name is whole.
        let name = path.map { ($0 as NSString).lastPathComponent } ?? sample.name
        return AppIdentity(id: "process:\(name)", name: friendlyNames[name] ?? name, path: nil)
    }

    private nonisolated static let friendlyNames: [String: String] = [
        "mDNSResponder": "DNS (macOS)",
        "com.apple.WebKit.Networking": "Safari & web views",
        "nsurlsessiond": "Background downloads",
        "softwareupdated": "Software Update",
        "cloudd": "iCloud",
        "bird": "iCloud Drive",
        "apsd": "Push notifications",
        "trustd": "Certificate checks",
        "mobileassetd": "System downloads",
    ]
}
