import XCTest
@testable import Perch

final class UpdateTests: XCTestCase {
    private func release(_ changes: [String: Any] = [:]) throws -> Data {
        let base = UpdateChecker.releases
        var json: [String: Any] = [
            "tag_name": "v0.2.0", "html_url": base + "tag/v0.2.0", "draft": false, "prerelease": false,
            "assets": [
                ["browser_download_url": base + "download/v0.2.0/checksums.txt"],
                ["browser_download_url": base + "download/v0.2.0/Perch-0.2.0.dmg"],
            ],
        ]
        json.merge(changes) { $1 }
        return try JSONSerialization.data(withJSONObject: json)
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(UpdateChecker.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(UpdateChecker.isNewer("1.0", than: "0.9.9"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.0.9", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("9.9-beta", than: "0.1.0"), "not a finished version")
        XCTAssertFalse(UpdateChecker.isNewer("", than: "0.1.0"))
    }

    func testReadsTheDiskImageOfANewerRelease() throws {
        let update = try XCTUnwrap(UpdateChecker.update(from: release(), newerThan: "0.1.0"))
        XCTAssertEqual(update.version, "0.2.0")
        XCTAssertEqual(update.download.lastPathComponent, "Perch-0.2.0.dmg")

        let page = try XCTUnwrap(UpdateChecker.update(from: release(["assets": [Any]()]), newerThan: "0.1.0"))
        XCTAssertEqual(page.download.lastPathComponent, "v0.2.0", "the release's page without a disk image")

        XCTAssertNil(UpdateChecker.update(from: try release(), newerThan: "0.2.0"))
        XCTAssertNil(UpdateChecker.update(from: try release(["prerelease": true]), newerThan: "0.1.0"))
        XCTAssertNil(UpdateChecker.update(from: Data("not json".utf8), newerThan: "0.1.0"))
    }

    func testOnlyFollowsLinksToPerchsReleases() throws {
        let elsewhere = try release([
            "html_url": "https://example.com/perch",
            "assets": [["browser_download_url": "https://github.com/someone/else/releases/download/v1/Perch.dmg"]],
        ])
        XCTAssertNil(UpdateChecker.update(from: elsewhere, newerThan: "0.1.0"))
    }

    func testOnlyAWholeChecksumCounts() throws {
        let hex = String(repeating: "0a", count: 32)
        XCTAssertEqual(UpdateChecker.sha256(from: "sha256:" + hex.uppercased()), hex)
        for wrong in [nil, "", hex, "md5:" + hex, "sha256:0a", "sha256:" + String(repeating: "zz", count: 32)] {
            XCTAssertNil(UpdateChecker.sha256(from: wrong))
        }
        let link = UpdateChecker.releases + "download/v0.2.0/Perch-0.2.0.dmg"
        let data = try release(["assets": [["browser_download_url": link, "digest": "sha256:" + hex]]])
        XCTAssertEqual(UpdateChecker.update(from: data, newerThan: "0.1.0")?.sha256, hex)
    }

    /// Downloads, opens, checks and puts in place a disk image made here, the way a real one is.
    func testInstallsOnlyWhatChecksOut() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("perch-update-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let image = folder.appendingPathComponent("Perch.dmg")
        let source = folder.appendingPathComponent("source")
        let id = "com.example.perch-test"
        let new = try makeApp(in: source, id: id, version: "2.0.0")
        try shell("/usr/bin/hdiutil", "create", "-srcfolder", source.path, "-fs", "HFS+", "-format", "UDZO", image.path)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServedFile.self]
        ServedFile.data = try Data(contentsOf: image)
        let session = URLSession(configuration: configuration)
        let sum = try UpdateInstaller.checksum(of: image)
        let link = try XCTUnwrap(URL(string: UpdateChecker.releases + "download/v2.0.0/Perch-2.0.0.dmg"))
        let work = folder.appendingPathComponent("work")

        func problem(sha256: String?, id: String) async -> UpdateInstaller.Problem? {
            do {
                _ = try await UpdateInstaller.prepare(.init(version: "2.0.0", download: link, sha256: sha256), bundleID: id, in: work, session: session)
                return nil
            } catch { return error as? UpdateInstaller.Problem }
        }
        let noChecksum = await problem(sha256: nil, id: id)
        XCTAssertEqual(noChecksum, .checksum)
        let otherFile = await problem(sha256: String(repeating: "0", count: 64), id: id)
        XCTAssertEqual(otherFile, .checksum)
        XCTAssertThrowsError(try UpdateInstaller.check(new, version: "3.0.0", bundleID: id)) {
            XCTAssertEqual($0 as? UpdateInstaller.Problem, .wrongVersion)
        }
        let otherApp = await problem(sha256: sum, id: "com.example.other")
        XCTAssertEqual(otherApp, .notPerch)
        XCTAssertFalse(files.fileExists(atPath: work.appendingPathComponent("Perch.app").path), "nothing refused is kept")

        let ready = try await UpdateInstaller.prepare(.init(version: "2.0.0", download: link, sha256: sum), bundleID: id, in: work, session: session)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: work.path), ["Perch.app"], "the image is gone")

        // Changed after it was signed.
        try Data("x".utf8).write(to: new.appendingPathComponent("Contents/Resources/note.txt"))
        XCTAssertThrowsError(try UpdateInstaller.check(new, version: "2.0.0", bundleID: id)) {
            XCTAssertEqual($0 as? UpdateInstaller.Problem, .damaged)
        }

        let installed = try makeApp(in: folder.appendingPathComponent("Applications"), id: id, version: "1.0.0")
        XCTAssertTrue(UpdateInstaller.canReplace(installed))
        XCTAssertThrowsError(try UpdateInstaller.replace(installed, with: folder.appendingPathComponent("missing.app")))
        XCTAssertNoThrow(try UpdateInstaller.check(installed, version: "1.0.0", bundleID: id), "a failed swap leaves it alone")
        try UpdateInstaller.replace(installed, with: ready)
        XCTAssertNoThrow(try UpdateInstaller.check(installed, version: "2.0.0", bundleID: id))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path), ["Perch.app"])
    }

    /// Perch may die between opening the disk image and closing it.
    func testAnImageLeftOpenIsntInTheWay() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("perch-update-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source")
        let work = folder.appendingPathComponent("work")
        let mount = work.appendingPathComponent("image")
        let image = folder.appendingPathComponent("Perch.dmg")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("file"))
        try shell("/usr/bin/hdiutil", "create", "-srcfolder", source.path, "-fs", "HFS+", "-format", "UDZO", image.path)
        try shell("/usr/bin/hdiutil", "attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path)
        XCTAssertThrowsError(try files.removeItem(at: work), "it can't just be removed")

        await UpdateInstaller.clear(work)
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }

    /// Opening it while the old one still quits would only bring that one forward.
    func testReopensOnlyOnceTheOldOneIsGone() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("perch-reopen-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["60"]
        try old.run()

        let opened = folder.appendingPathComponent("it's open")
        try UpdateInstaller.reopenAfterQuitting(opened, process: old.processIdentifier, with: "/usr/bin/touch")
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(files.fileExists(atPath: opened.path))
        old.terminate()
        old.waitUntilExit()
        for _ in 0..<50 where !files.fileExists(atPath: opened.path) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(files.fileExists(atPath: opened.path))
    }

    /// One that comes out during a download isn't taken over then, so it has to be asked for again.
    @MainActor
    func testAReleaseFoundDuringADownloadIsFoundAgain() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServedRelease.self]
        ServedRelease.data = try release()
        let prefs = Preferences(defaults: .forTest())
        prefs.notifiedUpdate = "0.2.0"
        let checker = UpdateChecker(prefs: prefs, notifications: Notifications(), current: "0.1.0", session: URLSession(configuration: configuration))
        let url = try XCTUnwrap(URL(string: UpdateChecker.releases))

        checker.simulate(.init(version: "0.1.5", download: url), stage: .downloading)
        await checker.check()
        XCTAssertEqual(checker.available?.version, "0.1.5")
        checker.simulate(.init(version: "0.1.5", download: url), stage: .ready)
        await checker.check()
        XCTAssertEqual(checker.available?.version, "0.2.0")
        XCTAssertEqual(ServedRelease.unchanged, 0)
        await checker.check()
        XCTAssertEqual(checker.available?.version, "0.2.0")
        XCTAssertEqual(ServedRelease.unchanged, 1, "now it's known")
    }

    /// A click on a notification from before the last launch, when nothing is known yet.
    @MainActor
    func testAnOldNotificationStillLeadsToTheUpdate() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServedRelease.self]
        ServedRelease.data = try release()
        let prefs = Preferences(defaults: .forTest())
        prefs.notifiedUpdate = "0.2.0"
        let checker = UpdateChecker(prefs: prefs, notifications: Notifications(), current: "0.1.0", session: URLSession(configuration: configuration))
        // Stands in for going on, which would restart Perch or open the browser.
        var wentOn: [UpdateChecker.Stage] = []
        checker.isStandByShown = { wentOn.append(checker.stage); return true }

        await checker.proceedFromNotification()
        XCTAssertEqual(checker.available?.version, "0.2.0")
        XCTAssertEqual(wentOn, [.waiting])

        checker.simulate(checker.available, stage: .downloading)
        let click = Task { await checker.proceedFromNotification() }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(wentOn.count, 1, "not before it's here")
        checker.simulate(checker.available, stage: .ready)
        await click.value
        XCTAssertEqual(wentOn, [.waiting, .ready])
    }

    /// Quitting would open the Mac without Touch ID or the password.
    @MainActor
    func testNothingGoesOnWhileStandByIsShown() throws {
        let checker = UpdateChecker(prefs: Preferences(defaults: .forTest()), notifications: Notifications(), current: "0.1.0")
        var asked = 0
        checker.isStandByShown = { asked += 1; return true }
        checker.simulate(.init(version: "0.2.0", download: try XCTUnwrap(URL(string: UpdateChecker.releases))), stage: .ready)
        checker.proceed()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(checker.stage, .ready)
    }

    func testLeavesAnAppItCantReplaceAlone() {
        XCTAssertFalse(UpdateInstaller.canReplace(URL(fileURLWithPath: "/System/Applications/Mail.app")))
        XCTAssertFalse(UpdateInstaller.canReplace(URL(fileURLWithPath: "/usr/local/bin/perch")))
        XCTAssertFalse(UpdateInstaller.canReplace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Perch.app")))
    }

    /// Perch's own binary in a small signed bundle.
    private func makeApp(in folder: URL, id: String, version: String) throws -> URL {
        let files = FileManager.default
        let app = folder.appendingPathComponent("Perch.app")
        for part in ["MacOS", "Resources"] {
            try files.createDirectory(at: app.appendingPathComponent("Contents/\(part)"), withIntermediateDirectories: true)
        }
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("perch-hook")
        try files.copyItem(at: binary, to: app.appendingPathComponent("Contents/MacOS/Perch"))
        let info: [String: Any] = [
            "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Perch",
            "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "14.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try shell("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        return app
    }

    private func shell(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, tool)
    }

    @MainActor
    func testGreetsOnlyTheFirstLaunchOfANewerVersion() throws {
        let defaults = UserDefaults.forTest()
        func launch(_ version: String) -> Bool {
            UpdateChecker(prefs: Preferences(defaults: defaults), notifications: Notifications(), current: version).isFirstLaunchOfUpdate()
        }
        XCTAssertFalse(launch("0.2.0"), "the first one ever isn't an update")
        XCTAssertFalse(launch("0.2.0"))
        XCTAssertTrue(launch("0.3.0"))
        XCTAssertFalse(launch("0.3.0"))
        XCTAssertFalse(launch("0.2.0"))
    }

    @MainActor
    func testLaterHidesOnlyThatVersion() throws {
        let defaults = UserDefaults.forTest()
        let prefs = Preferences(defaults: defaults)
        let checker = UpdateChecker(prefs: prefs, notifications: Notifications(), current: "0.1.0")
        let url = try XCTUnwrap(URL(string: UpdateChecker.releases))
        XCTAssertNil(checker.offered)
        checker.simulate(.init(version: "0.2.0", download: url))
        XCTAssertEqual(checker.offered?.version, "0.2.0")
        checker.putOff()
        XCTAssertNil(checker.offered)
        XCTAssertNotNil(checker.available, "Settings still has it")
        checker.simulate(.init(version: "0.3.0", download: url))
        XCTAssertEqual(checker.offered?.version, "0.3.0")
        prefs.checksForUpdates = false
        XCTAssertNil(checker.offered)
    }

    /// "updated to …" comes once, right when Stay Awake comes on for the agents.
    @MainActor
    func testKeptMessageHasItsTimeAndTheLatestOtherComesAfter() async throws {
        func message(_ title: String) -> HUDMessage { HUDMessage(symbol: "sun.max", title: title, value: "", tint: .green) }
        let hud = HUDCenter()
        hud.show(message("updated"), for: 0.2, keep: true)
        hud.show(message("first"), for: 60)
        hud.show(message("second"), for: 60)
        XCTAssertEqual(hud.current?.title, "updated")
        for _ in 0..<100 where hud.current?.title == "updated" { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(hud.current?.title, "second")
        hud.show(message("third"), for: 60)
        XCTAssertEqual(hud.current?.title, "third", "only a kept message makes others wait")
        hud.dismiss()
        XCTAssertNil(hud.current)
    }
}

/// Answers like GitHub: with `data` and its tag, or that it's unchanged to who knows the tag.
private final class ServedRelease: URLProtocol {
    nonisolated(unsafe) static var data = Data()
    nonisolated(unsafe) static var unchanged = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let isKnown = request.value(forHTTPHeaderField: "If-None-Match") == "\"tag\""
        if isKnown { Self.unchanged += 1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: isKnown ? 304 : 200, httpVersion: nil, headerFields: ["ETag": "\"tag\""])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !isKnown { client?.urlProtocol(self, didLoad: Self.data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers every request with `data`, so no test needs the network.
private final class ServedFile: URLProtocol {
    nonisolated(unsafe) static var data = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
