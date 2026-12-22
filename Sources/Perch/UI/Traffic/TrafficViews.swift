import AppKit
import SwiftUI

/// Today's top apps under the Network tile, opened by clicking it, with a link to the history.
struct TrafficAppsList: View {
    @Environment(AppModel.self) private var app

    static let maxApps = 5
    static let rowHeight: CGFloat = 28
    static let gap: CGFloat = 6

    /// The list's height for `appCount` apps today, footer included.
    static func height(appCount: Int) -> CGFloat {
        gap + CGFloat(max(1, min(appCount, maxApps)) + 1) * rowHeight
    }

    var body: some View {
        let apps = app.traffic.today?.rankedApps ?? []

        VStack(spacing: 0) {
            if apps.isEmpty {
                Text("No app traffic counted yet today")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Self.rowHeight)
            }
            ForEach(apps.prefix(Self.maxApps)) { usage in
                TrafficAppRow(usage: usage)
                    .frame(height: Self.rowHeight)
            }
            Button {
                app.openSettingsTab(.data)
            } label: {
                HStack(spacing: 4) {
                    Text(apps.count > Self.maxApps ? "All \(apps.count) apps, history and alerts" : "History and alerts")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, Self.gap)
        .padding(.horizontal, NotchModel.List.rowInset)
    }
}

/// "[icon] Brave Browser ········ ↓ 1.2 GB  ↑ 30 MB"
struct TrafficAppRow: View {
    let usage: AppUsage
    var isDark = true

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(path: usage.path)
            Text(usage.name)
                .font(.system(size: 12.5))
                .foregroundStyle(isDark ? Ink.primary : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            TrafficAmounts(received: usage.received, sent: usage.sent, isDark: isDark)
        }
    }
}

/// "↓ 1.2 GB  ↑ 30 MB" in fixed columns, so rows line up.
struct TrafficAmounts: View {
    let received: Int64
    let sent: Int64
    var isDark = true

    var body: some View {
        HStack(spacing: 10) {
            amount("arrow.down", received).frame(minWidth: 62, alignment: .trailing)
            amount("arrow.up", sent).frame(minWidth: 62, alignment: .trailing)
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .foregroundStyle(isDark ? Ink.secondary : Color.secondary)
    }

    private func amount(_ symbol: String, _ bytes: Int64) -> some View {
        Text("\(Image(systemName: symbol)) \(ByteFormat.data(bytes))")
    }
}

/// An app's icon, or a gear for a process outside an app.
struct AppIconView: View {
    let path: String?
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let path, let icon = AppIconCache.icon(for: path) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: size * 0.7))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage? {
        if let icon = icons[path] { return icon }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}

// MARK: Settings

struct DataSettings: View {
    @Environment(AppModel.self) private var app

    private static let dailyLimits = [0, 1_000, 2_000, 5_000, 10_000, 20_000, 50_000]
    private static let appLimits = [0, 100, 250, 500, 1_000, 2_000]

    var body: some View {
        @Bindable var prefs = app.prefs
        let log = app.traffic.log

        SettingsPage {
            Section {
                PaneHeader(tab: .data, text: "What this Mac and its apps downloaded and uploaded.") {
                    if let today = log.today() {
                        Text(ByteFormat.data(today.total)).font(.title3).fontWeight(.semibold).monospacedDigit()
                    }
                }
            }

            Section {
                Picker("Alert when today's data passes", selection: $prefs.dataDailyLimitMB) {
                    ForEach(Self.dailyLimits, id: \.self) { Text(Self.label($0)).tag($0) }
                }
                Picker("Alert when one app uses", selection: $prefs.dataAppLimitMB) {
                    ForEach(Self.appLimits, id: \.self) { Text(Self.label($0)).tag($0) }
                }
            } header: {
                Text("Alerts")
            } footer: {
                Footnote("An app's use is counted over 10 minutes; each app alerts at most once an hour. Alerts slide out of the notch.")
            }

            Section {
                if let today = log.today(), !today.apps.isEmpty {
                    DayTotalRow(title: "Total", day: today)
                    ForEach(today.rankedApps) { TrafficAppRow(usage: $0, isDark: false) }
                } else {
                    Text("No app traffic counted yet today.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Today")
            } footer: {
                Footnote("Apps are counted with their helpers. The total is everything over Wi-Fi, Ethernet and tethering, so it can be more than the apps add up to.")
            }

            Section("Earlier") {
                let days = log.pastDays()
                if days.isEmpty {
                    Text("Days show up here once they're over; Perch keeps the last 30.").foregroundStyle(.secondary)
                }
                ForEach(days) { day in
                    DisclosureGroup {
                        ForEach(day.rankedApps) { TrafficAppRow(usage: $0, isDark: false) }
                    } label: {
                        DayTotalRow(title: day.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), day: day)
                    }
                }
            }
        }
    }

    private static func label(_ megabytes: Int) -> String {
        megabytes == 0 ? "Never" : ByteFormat.data(Int64(megabytes) * 1_000_000)
    }
}

private struct DayTotalRow: View {
    let title: String
    let day: DayTraffic

    var body: some View {
        HStack {
            Text(title).fontWeight(.medium)
            Spacer()
            Text(ByteFormat.data(day.total)).fontWeight(.medium).monospacedDigit()
            TrafficAmounts(received: day.received, sent: day.sent, isDark: false)
        }
    }
}
