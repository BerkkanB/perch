import Foundation

/// Something worth a message in the notch.
enum DataAlert: Equatable {
    /// Today's traffic passed the daily limit.
    case dailyLimit(total: Int64, limit: Int64)
    /// One app used a lot in the last few minutes.
    case app(name: String, bytes: Int64)
}

/// Decides when to alert: once a day for the daily limit (again if the limit is raised past
/// today's total), and at most hourly for each app that uses a lot in a short time.
struct DataAlerts: Codable, Equatable {
    static let window: TimeInterval = 10 * 60
    static let appQuietPeriod: TimeInterval = 60 * 60

    private struct Sample: Codable, Equatable {
        var date: Date
        var bytes: [String: Int64]
    }

    private var recent: [Sample] = []
    private var limitAlertedDay: Date?
    private var limitAlerted: Int64 = 0
    private var appAlertedAt: [String: Date] = [:]

    mutating func check(
        todayTotal: Int64,
        sample: [String: AppUsage],
        dailyLimit: Int64,
        appLimit: Int64,
        now: Date,
        calendar: Calendar = .current
    ) -> [DataAlert] {
        var alerts: [DataAlert] = []

        let today = calendar.startOfDay(for: now)
        if dailyLimit > 0, todayTotal >= dailyLimit, limitAlertedDay != today || limitAlerted < dailyLimit {
            alerts.append(.dailyLimit(total: todayTotal, limit: dailyLimit))
            limitAlertedDay = today
            limitAlerted = dailyLimit
        }

        recent.append(Sample(date: now, bytes: sample.mapValues(\.total)))
        recent.removeAll { now.timeIntervalSince($0.date) > Self.window }
        appAlertedAt = appAlertedAt.filter { now.timeIntervalSince($0.value) < Self.appQuietPeriod }

        if appLimit > 0 {
            var sums: [String: Int64] = [:]
            for entry in recent {
                sums.merge(entry.bytes, uniquingKeysWith: +)
            }
            for (id, bytes) in sums.sorted(by: { $0.value > $1.value }) where bytes >= appLimit && appAlertedAt[id] == nil {
                alerts.append(.app(name: sample[id]?.name ?? Self.name(from: id), bytes: bytes))
                appAlertedAt[id] = now
            }
        }
        return alerts
    }

    private static func name(from id: String) -> String {
        id.hasPrefix("process:") ? String(id.dropFirst("process:".count)) : id
    }
}
