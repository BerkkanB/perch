import Darwin
import Foundation

/// Bytes received and sent over the network today.
struct DataUsageReading: Equatable {
    var received: Int64
    var sent: Int64

    var total: Int64 { received + sent }
}

/// Adds up today's network traffic from the interfaces' byte counters.
///
/// The counters run from boot and survive Perch quitting, so the last ones read are saved: when
/// Perch starts again, the traffic in between still counts. Only a restart of the Mac while Perch
/// isn't running loses what was sent before it. Traffic is counted on the `en` interfaces (Wi-Fi,
/// Ethernet, a tethered iPhone), not on VPN tunnels, whose traffic those interfaces already carry.
struct DataUsageCounter: Codable, Equatable {
    /// Counters as the interfaces report them.
    struct Counters: Codable, Equatable {
        var received: UInt64
        var sent: UInt64
    }

    /// Midnight of the day `received` and `sent` belong to.
    private(set) var day: Date
    private(set) var received: Int64 = 0
    private(set) var sent: Int64 = 0
    /// When the Mac started; a different one means the counters started over.
    private var boot: Date?
    private var last: [String: Counters] = [:]

    init(day: Date) {
        self.day = day
    }

    var reading: DataUsageReading {
        DataUsageReading(received: received, sent: sent)
    }

    /// Adds what each interface counted since the last reading.
    mutating func record(_ counters: [String: Counters], boot: Date?, now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        if today != day {
            day = today
            received = 0
            sent = 0
        }

        // A restart resets every counter (the boot time can drift a little when the clock is set);
        // an interface can also reset its own when it reattaches.
        let restarted = if let boot, let previousBoot = self.boot { abs(boot.timeIntervalSince(previousBoot)) > 60 } else { false }
        for (name, current) in counters {
            // An interface Perch hasn't seen yet: what it counted so far may be from before today.
            guard let previous = restarted ? Counters(received: 0, sent: 0) : last[name] else { continue }
            received += Self.delta(current.received, since: previous.received)
            sent += Self.delta(current.sent, since: previous.sent)
        }
        last = counters
        self.boot = boot ?? self.boot
    }

    private static func delta(_ current: UInt64, since previous: UInt64) -> Int64 {
        Int64(clamping: current >= previous ? current - previous : current)
    }
}

enum NetworkCounters {
    /// Byte counters of the `en` interfaces, by name.
    static func read() -> [String: DataUsageCounter.Counters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return [:] }

        var counters: [String: DataUsageCounter.Counters] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil {
                        let interface = String(cString: name)
                        if interface.hasPrefix("en") {
                            counters[interface] = .init(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
                        }
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return counters
    }

    /// When the Mac last started.
    static func bootTime() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }
}
