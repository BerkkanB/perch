import Carbon.HIToolbox
import XCTest
@testable import Perch

final class PMSetTests: XCTestCase {
    func testReadsSleepDisabled() {
        let output = """
        System-wide power settings:
         SleepDisabled\t\t1
        Currently in use:
         standby              1
         sleep                1 (sleep prevented by powerd)
        """
        XCTAssertTrue(PMSet.parseSleepDisabled(output))
    }

    func testReadsSleepAllowed() {
        XCTAssertFalse(PMSet.parseSleepDisabled("System-wide power settings:\n SleepDisabled\t\t0\n"))
    }

    func testMissingLineMeansSleepAllowed() {
        XCTAssertFalse(PMSet.parseSleepDisabled("Currently in use:\n sleep 1\n"))
    }

    func testCommand() {
        XCTAssertEqual(PMSet.command(disableSleep: true), ["/usr/bin/pmset", "-a", "disablesleep", "1"])
        XCTAssertEqual(PMSet.command(disableSleep: false), ["/usr/bin/pmset", "-a", "disablesleep", "0"])
    }
}

final class SudoersRuleTests: XCTestCase {
    func testRuleAllowsOnlyTheGivenCommands() throws {
        let rule = try PrivilegedAccess.ruleText(user: "dev", commands: [
            PMSet.command(disableSleep: false),
            PMSet.command(disableSleep: true),
        ])
        XCTAssertTrue(rule.hasSuffix(
            "dev ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        ))
        XCTAssertFalse(rule.contains("'"), "Lines are single-quoted in the install script")
    }

    func testRejectsUnsafeUserNames() {
        XCTAssertThrowsError(try PrivilegedAccess.ruleText(user: "bob ALL=(ALL) ALL", commands: []))
        XCTAssertThrowsError(try PrivilegedAccess.ruleText(user: "", commands: []))
    }

    func testEscapesSudoersSpecialCharacters() {
        XCTAssertEqual(PrivilegedAccess.escapeSudoersArgument("a,b:c=d\\e"), #"a\,b\:c\=d\\e"#)
    }

    func testInstallScriptChecksBeforeMovingIntoPlace() throws {
        let script = PrivilegedAccess.installScript(ruleText: "line one\nline two")
        let check = try XCTUnwrap(script.range(of: "visudo -cqf"))
        let move = try XCTUnwrap(script.range(of: "/bin/mv -f"))
        XCTAssertLessThan(check.lowerBound, move.lowerBound)
        XCTAssertTrue(script.contains("'line one' 'line two'"))
    }

    func testTheFirstSwitchRunsEvenIfTheRuleCantBeInstalled() {
        let script = PrivilegedAccess.setupScript(ruleText: "rule", command: PMSet.command(disableSleep: true))
        XCTAssertTrue(script.hasPrefix("( /bin/mkdir"))
        XCTAssertTrue(script.hasSuffix("exit 1; } ); '/usr/bin/pmset' '-a' 'disablesleep' '1'"))
    }

    @MainActor
    func testTheRuleIsValidForSudo() throws {
        let rule = try PrivilegedAccess.ruleText(user: "dev", commands: [PMSet.command(disableSleep: false), PMSet.command(disableSleep: true)])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("perch-rule-\(UUID().uuidString)")
        try (rule + "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(Shell.runSync("/usr/sbin/visudo", ["-cqf", file.path]).succeeded)
    }

    func testShellQuote() {
        XCTAssertEqual(PrivilegedAccess.shellQuote("it's"), #"'it'\''s'"#)
    }
}

final class FormattingTests: XCTestCase {
    func testPresets() {
        XCTAssertEqual(DurationFormat.preset(15 * 60), "15m")
        XCTAssertEqual(DurationFormat.preset(60 * 60), "1h")
        XCTAssertEqual(DurationFormat.preset(90 * 60), "1h 30m")
    }

    func testCompact() {
        XCTAssertEqual(DurationFormat.compact(30), "30s")
        XCTAssertEqual(DurationFormat.compact(42 * 60), "42m")
        XCTAssertEqual(DurationFormat.compact(2 * 60 * 60), "2h")
        XCTAssertEqual(DurationFormat.compact(65 * 60), "1h 5m")
    }

    func testClock() {
        XCTAssertEqual(DurationFormat.clock(8.2), "0:09")
        XCTAssertEqual(DurationFormat.clock(29 * 60 + 41), "29:41")
        XCTAssertEqual(DurationFormat.clock(60 * 60), "1:00:00")
        XCTAssertEqual(DurationFormat.clock(2 * 3600 + 5 * 60 + 3), "2:05:03")
        XCTAssertEqual(DurationFormat.clock(-3), "0:00")
    }

    func testRemaining() {
        XCTAssertEqual(DurationFormat.remaining(59), "59s left")
        XCTAssertEqual(DurationFormat.remaining(61), "2m left")
        XCTAssertEqual(DurationFormat.remaining(3_900), "1h 05m left")
    }

    func testKeyComboDisplay() {
        XCTAssertEqual(KeyCombo.stayAwakeDefault.keycaps.dropLast(), ["⌃", "⌥", "⌘"])
        XCTAssertEqual(KeyCombo(keyCode: kVK_F5, modifiers: []).keyName, "F5")
        XCTAssertEqual(KeyCombo(keyCode: kVK_Space, modifiers: .command).display, "⌘Space")
    }
}

@MainActor
final class AutoOffTimerTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "perch.tests.\(UUID().uuidString)")
    }

    func testFiresAndClears() async throws {
        let timer = AutoOffTimer(storageKey: "t", defaults: defaults)
        let fired = expectation(description: "fired")
        timer.onExpire = { fired.fulfill() }
        timer.start(duration: 0.05)
        XCTAssertTrue(timer.isRunning)
        await fulfillment(of: [fired], timeout: 2)
        XCTAssertFalse(timer.isRunning)
        XCTAssertNil(defaults.dictionary(forKey: "t"))
    }

    func testExtendAddsTimeAndKeepsItSaved() {
        let timer = AutoOffTimer(storageKey: "t", defaults: defaults)
        timer.start(duration: 30 * 60)
        let end = timer.endsAt ?? .distantPast
        timer.extend(by: 15 * 60)
        XCTAssertEqual(timer.duration, 45 * 60)
        XCTAssertEqual(timer.endsAt?.timeIntervalSince(end) ?? 0, 15 * 60, accuracy: 0.01)
        let restored = AutoOffTimer(storageKey: "t", defaults: defaults)
        XCTAssertEqual(restored.duration, 45 * 60)
        timer.cancel()
    }

    func testExtendDoesNothingWithoutATimer() {
        let timer = AutoOffTimer(storageKey: "t", defaults: defaults)
        timer.extend(by: 15 * 60)
        XCTAssertFalse(timer.isRunning)
    }

    func testSurvivesRelaunch() {
        let first = AutoOffTimer(storageKey: "t", defaults: defaults)
        first.start(duration: 600)
        let restored = AutoOffTimer(storageKey: "t", defaults: defaults)
        XCTAssertEqual(restored.duration, 600)
        XCTAssertEqual(restored.endsAt?.timeIntervalSince1970 ?? 0, first.endsAt?.timeIntervalSince1970 ?? 1, accuracy: 0.01)
        first.cancel()
    }
}

final class ClosedLidTests: XCTestCase {
    func testClosedLidSleeps() {
        XCTAssertTrue(PowerMonitor.closedLidShouldSleep(lidClosed: true, externalDisplay: false, onACPower: false))
        XCTAssertTrue(PowerMonitor.closedLidShouldSleep(lidClosed: true, externalDisplay: false, onACPower: true))
    }

    func testExternalDisplayOnBatteryStillSleeps() {
        XCTAssertTrue(PowerMonitor.closedLidShouldSleep(lidClosed: true, externalDisplay: true, onACPower: false))
    }

    func testClamshellModeStaysAwake() {
        XCTAssertFalse(PowerMonitor.closedLidShouldSleep(lidClosed: true, externalDisplay: true, onACPower: true))
    }

    func testOpenLidNeverForcesSleep() {
        XCTAssertFalse(PowerMonitor.closedLidShouldSleep(lidClosed: false, externalDisplay: false, onACPower: false))
    }
}

final class SystemReadingTests: XCTestCase {
    func testStorageSizesAreDecimalLikeFinder() {
        XCTAssertEqual(ByteFormat.storage(82_400_000_000), "82 GB")
        XCTAssertEqual(ByteFormat.storage(8_440_000_000), "8.4 GB")
        XCTAssertEqual(ByteFormat.storage(1_240_000_000_000), "1.2 TB")
        XCTAssertEqual(ByteFormat.storage(2_000_000_000_000), "2 TB")
        XCTAssertEqual(ByteFormat.storage(640_000_000), "640 MB")
    }

    func testMemorySizesAreBinaryLikeActivityMonitor() {
        XCTAssertEqual(ByteFormat.memory(16 * ByteFormat.gibibyte), "16 GB")
        XCTAssertEqual(ByteFormat.memory(11 * ByteFormat.gibibyte + ByteFormat.gibibyte / 5), "11.2 GB")
        XCTAssertEqual(ByteFormat.memory(640 << 20), "640 MB")
        XCTAssertEqual(ByteFormat.memory(17 * ByteFormat.gibibyte + ByteFormat.gibibyte * 3 / 5, of: 24 * ByteFormat.gibibyte), "17.6 of 24 GB")
        XCTAssertEqual(ByteFormat.memory(640 << 20, of: 8 * ByteFormat.gibibyte), "640 MB of 8 GB")
    }

    func testStorageLevelsAreInGigabytes() {
        let gigabyte = ByteFormat.gigabyte
        XCTAssertEqual(StorageReading(total: 494 * gigabyte, available: 82 * gigabyte).level, .ok)
        XCTAssertEqual(StorageReading(total: 494 * gigabyte, available: 25 * gigabyte).level, .low)
        XCTAssertEqual(StorageReading(total: 2_000 * gigabyte, available: 9 * gigabyte).level, .critical)
    }

    func testUsedFraction() {
        let storage = StorageReading(total: 400, available: 100)
        XCTAssertEqual(storage.used, 300)
        XCTAssertEqual(storage.usedFraction, 0.75)
        XCTAssertEqual(MemoryReading(total: 0, used: 10, swapUsed: 0, pressure: .normal).usedFraction, 0)
    }
}

final class DataUsageTests: XCTestCase {
    typealias Counters = DataUsageCounter.Counters

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testTheFirstReadingOnlySetsTheStartingPoint() {
        let boot = date(1, 8)
        var counter = DataUsageCounter(day: calendar.startOfDay(for: date(4, 9)))
        counter.record(["en0": Counters(received: 5_000, sent: 1_000)], boot: boot, now: date(4, 9), calendar: calendar)
        XCTAssertEqual(counter.reading, DataUsageReading(received: 0, sent: 0))

        counter.record(["en0": Counters(received: 8_000, sent: 1_500)], boot: boot, now: date(4, 10), calendar: calendar)
        XCTAssertEqual(counter.reading, DataUsageReading(received: 3_000, sent: 500))
    }

    func testANewDayStartsFromZero() {
        let boot = date(1, 8)
        var counter = DataUsageCounter(day: calendar.startOfDay(for: date(3, 22)))
        counter.record(["en0": Counters(received: 1_000, sent: 100)], boot: boot, now: date(3, 22), calendar: calendar)
        counter.record(["en0": Counters(received: 4_000, sent: 400)], boot: boot, now: date(3, 23), calendar: calendar)
        XCTAssertEqual(counter.reading.total, 3_300)

        counter.record(["en0": Counters(received: 4_500, sent: 450)], boot: boot, now: date(4, 0), calendar: calendar)
        XCTAssertEqual(counter.reading, DataUsageReading(received: 500, sent: 50))
        XCTAssertEqual(counter.day, calendar.startOfDay(for: date(4, 0)))
    }

    func testARestartCountsEverythingSinceBoot() {
        var counter = DataUsageCounter(day: calendar.startOfDay(for: date(4, 9)))
        counter.record(["en0": Counters(received: 900_000, sent: 9_000)], boot: date(1, 8), now: date(4, 9), calendar: calendar)
        // After the restart the counters are higher than before, but they started over.
        counter.record(["en0": Counters(received: 2_000_000, sent: 20_000)], boot: date(4, 12), now: date(4, 13), calendar: calendar)
        XCTAssertEqual(counter.reading, DataUsageReading(received: 2_000_000, sent: 20_000))
    }

    func testAnInterfaceThatResetsOrAppearsIsHandled() {
        let boot = date(1, 8)
        var counter = DataUsageCounter(day: calendar.startOfDay(for: date(4, 9)))
        counter.record(["en0": Counters(received: 10_000, sent: 1_000)], boot: boot, now: date(4, 9), calendar: calendar)
        counter.record(
            ["en0": Counters(received: 2_000, sent: 200), "en5": Counters(received: 70_000, sent: 7_000)],
            boot: boot, now: date(4, 10), calendar: calendar
        )
        XCTAssertEqual(counter.reading, DataUsageReading(received: 2_000, sent: 200))

        counter.record(
            ["en0": Counters(received: 3_000, sent: 300), "en5": Counters(received: 71_000, sent: 7_100)],
            boot: boot, now: date(4, 11), calendar: calendar
        )
        XCTAssertEqual(counter.reading, DataUsageReading(received: 4_000, sent: 400))
    }

    func testItSurvivesBeingSaved() throws {
        var counter = DataUsageCounter(day: calendar.startOfDay(for: date(4, 9)))
        counter.record(["en0": Counters(received: 1, sent: 1)], boot: date(1, 8), now: date(4, 9), calendar: calendar)
        counter.record(["en0": Counters(received: 501, sent: 51)], boot: date(1, 8), now: date(4, 10), calendar: calendar)
        var restored = try JSONDecoder().decode(DataUsageCounter.self, from: JSONEncoder().encode(counter))
        XCTAssertEqual(restored, counter)
        restored.record(["en0": Counters(received: 1_501, sent: 151)], boot: date(1, 8), now: date(4, 11), calendar: calendar)
        XCTAssertEqual(restored.reading, DataUsageReading(received: 1_500, sent: 150))
    }

    func testDataSizes() {
        XCTAssertEqual(ByteFormat.data(1_440_000_000), "1.4 GB")
        XCTAssertEqual(ByteFormat.data(640_000_000), "640 MB")
        XCTAssertEqual(ByteFormat.data(1_520_000), "1.5 MB")
        XCTAssertEqual(ByteFormat.data(12_400), "12 KB")
    }

    func testTheInterfacesCanBeRead() {
        // Every Mac has at least en0; the counters only grow.
        let first = NetworkCounters.read()
        XCTAssertNotNil(first["en0"])
        XCTAssertNotNil(NetworkCounters.bootTime())
    }
}

final class AppTrafficTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Helpers count for their app; other processes by name.
    private func identify(_ sample: ProcessSample) -> AppIdentity {
        sample.name.hasPrefix("Slack")
            ? AppIdentity(id: "com.tinyspeck.slackmacgap", name: "Slack", path: "/Applications/Slack.app")
            : AppIdentity(id: "process:\(sample.name)", name: sample.name)
    }

    func testNettopOutputIsParsed() {
        let text = """
        ,bytes_in,bytes_out,
        Slack Helper.885,125637,43152,
        mDNSResponder.448,1354158410,53805841,
        odd,name.12,5,6,
        garbage line
        """
        XCTAssertEqual(ProcessTraffic.parse(text), [
            ProcessSample(pid: 885, name: "Slack Helper", received: 125_637, sent: 43_152),
            ProcessSample(pid: 448, name: "mDNSResponder", received: 1_354_158_410, sent: 53_805_841),
            ProcessSample(pid: 12, name: "odd,name", received: 5, sent: 6),
        ])
    }

    func testSamplesAddUpPerAppAndNewProcessesCountInFull() {
        let boot = date(1, 8)
        var log = TrafficLog()
        log.record([ProcessSample(pid: 1, name: "Slack Helper", received: 1_000, sent: 100)], identify: identify, boot: boot, now: date(4, 9), calendar: calendar)
        XCTAssertTrue(log.today(now: date(4, 9), calendar: calendar)?.apps.isEmpty ?? true, "the first sample is only a starting point")

        let used = log.record([
            ProcessSample(pid: 1, name: "Slack Helper", received: 1_500, sent: 150),
            ProcessSample(pid: 2, name: "Slack Helper (GPU)", received: 300, sent: 30),
            ProcessSample(pid: 3, name: "curl", received: 9_000, sent: 90),
        ], identify: identify, boot: boot, now: date(4, 9, 1), calendar: calendar)

        XCTAssertEqual(used["com.tinyspeck.slackmacgap"]?.received, 800)
        let today = try! XCTUnwrap(log.today(now: date(4, 9, 1), calendar: calendar))
        XCTAssertEqual(today.rankedApps.map(\.name), ["curl", "Slack"])
        XCTAssertEqual(today.apps["com.tinyspeck.slackmacgap"]?.sent, 80)
    }

    func testDaysRollOverAndOnlyThirtyAreKept() {
        let boot = date(1, 8)
        var log = TrafficLog()
        var counter: UInt64 = 0
        for day in 1...31 {
            counter += 1_000
            log.record([ProcessSample(pid: 1, name: "curl", received: counter, sent: 0)], identify: identify, boot: boot,
                       now: calendar.date(byAdding: .day, value: day, to: date(1, 12))!, calendar: calendar)
        }
        XCTAssertEqual(log.days.count, TrafficLog.keptDays)
        XCTAssertEqual(log.days.last?.apps["process:curl"]?.received, 1_000)
    }

    func testARestartCountsEveryProcessInFull() {
        var log = TrafficLog()
        log.record([ProcessSample(pid: 1, name: "curl", received: 50_000, sent: 0)], identify: identify, boot: date(1, 8), now: date(4, 9), calendar: calendar)
        log.record([ProcessSample(pid: 1, name: "curl", received: 70_000, sent: 0)], identify: identify, boot: date(4, 10), now: date(4, 11), calendar: calendar)
        XCTAssertEqual(log.today(now: date(4, 11), calendar: calendar)?.apps["process:curl"]?.received, 70_000)
    }

    func testTheDailyLimitAlertsOnceADay() {
        var alerts = DataAlerts()
        let limit: Int64 = 5_000_000_000
        XCTAssertEqual(alerts.check(todayTotal: 4_900_000_000, sample: [:], dailyLimit: limit, appLimit: 0, now: date(4, 9), calendar: calendar), [])
        XCTAssertEqual(alerts.check(todayTotal: 5_100_000_000, sample: [:], dailyLimit: limit, appLimit: 0, now: date(4, 10), calendar: calendar),
                       [.dailyLimit(total: 5_100_000_000, limit: limit)])
        XCTAssertEqual(alerts.check(todayTotal: 6_000_000_000, sample: [:], dailyLimit: limit, appLimit: 0, now: date(4, 11), calendar: calendar), [])
        // Raising the limit past today's total arms it again.
        XCTAssertEqual(alerts.check(todayTotal: 10_500_000_000, sample: [:], dailyLimit: 10_000_000_000, appLimit: 0, now: date(4, 12), calendar: calendar).count, 1)
        XCTAssertEqual(alerts.check(todayTotal: 5_200_000_000, sample: [:], dailyLimit: limit, appLimit: 0, now: date(5, 12), calendar: calendar).count, 1)
    }

    func testAnAppAlertsWhenItUsesALotInTenMinutesThenWaitsAnHour() {
        var alerts = DataAlerts()
        let limit: Int64 = 500_000_000
        func sample(_ bytes: Int64) -> [String: AppUsage] {
            ["com.brave.Browser": AppUsage(id: "com.brave.Browser", name: "Brave Browser", received: bytes)]
        }
        XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample(200_000_000), dailyLimit: 0, appLimit: limit, now: date(4, 9, 0), calendar: calendar), [])
        XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample(200_000_000), dailyLimit: 0, appLimit: limit, now: date(4, 9, 5), calendar: calendar), [])
        XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample(200_000_000), dailyLimit: 0, appLimit: limit, now: date(4, 9, 9), calendar: calendar),
                       [.app(name: "Brave Browser", bytes: 600_000_000)])
        XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample(900_000_000), dailyLimit: 0, appLimit: limit, now: date(4, 9, 30), calendar: calendar), [])
        XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample(900_000_000), dailyLimit: 0, appLimit: limit, now: date(4, 10, 10), calendar: calendar).count, 1)
    }

    func testSlowUseSpreadOverMoreThanTenMinutesDoesNotAlert() {
        var alerts = DataAlerts()
        for minute in stride(from: 0, to: 60, by: 6) {
            let sample = ["process:curl": AppUsage(id: "process:curl", name: "curl", received: 200_000_000)]
            XCTAssertEqual(alerts.check(todayTotal: 0, sample: sample, dailyLimit: 0, appLimit: 500_000_000, now: date(4, 9, minute), calendar: calendar), [])
        }
    }

    func testRealProcessesCanBeReadAndNamed() {
        let samples = ProcessTraffic.read()
        XCTAssertFalse(samples.isEmpty)
        let finder = ProcessTraffic.identify(ProcessSample(pid: getpid(), name: "xctest", received: 0, sent: 0))
        XCTAssertFalse(finder.name.isEmpty)
    }
}
