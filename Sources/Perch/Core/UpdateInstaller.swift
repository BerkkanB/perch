import AppKit
import CryptoKit
import Foundation
import Security

/// Fetches a new version, checks it, and puts it in this one's place.
///
/// Releases aren't signed by a known developer, so what's trusted is what you would trust when
/// downloading by hand: GitHub's word, over HTTPS, on what Perch's own releases hold. The disk
/// image has to match the checksum GitHub publishes for it, and the app inside has to be Perch, in
/// the promised version, with its signature intact. Nothing in it runs before that, and it's only
/// put in place when you say so.
enum UpdateInstaller {
    enum Problem: String, Error {
        /// The download isn't what GitHub says it published.
        case checksum
        case diskImage, notPerch, wrongVersion, damaged
        case needsNewerMac
        case cantReplace
    }

    /// More than any Perch would be.
    static let maxBytes = 200_000_000

    /// Holds one checked version until you restart. In Caches, so macOS may clear it.
    static var folder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "perch")/Update", isDirectory: true)
    }

    // MARK: Getting it

    /// Downloads and checks `update`; returns the app, ready to be put in place.
    static func prepare(_ update: UpdateChecker.Update, bundleID: String, in folder: URL = folder, session: URLSession) async throws -> URL {
        guard let sha256 = update.sha256 else { throw Problem.checksum }
        let files = FileManager.default
        await clear(folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var request = URLRequest(url: update.download)
        request.setValue("Perch", forHTTPHeaderField: "User-Agent")
        let (downloaded, response) = try await session.download(for: request)
        defer { try? files.removeItem(at: downloaded) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let image = folder.appendingPathComponent("Perch.dmg")
        try files.moveItem(at: downloaded, to: image)
        defer { try? files.removeItem(at: image) }

        guard try checksum(of: image) == sha256 else { throw Problem.checksum }
        let app = try await copyApp(from: image, to: folder)
        do {
            try check(app, version: update.version, bundleID: bundleID)
        } catch {
            try? files.removeItem(at: app)
            throw error
        }
        return app
    }

    /// Removes `folder` with whatever an earlier attempt left there. If Perch died in the middle of
    /// one, the disk image is still mounted, and neither the folder nor the next image can be used.
    static func clear(_ folder: URL = folder) async {
        let mount = mountPoint(in: folder)
        if FileManager.default.fileExists(atPath: mount.path) { await detach(mount) }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func mountPoint(in folder: URL) -> URL {
        folder.appendingPathComponent("image", isDirectory: true)
    }

    private static func detach(_ mount: URL) async {
        _ = await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
    }

    static func checksum(of file: URL) throws -> String {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxBytes else { throw Problem.checksum }
        return SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    /// Copies Perch.app out of the disk image, mounted where Finder doesn't show it.
    private static func copyApp(from image: URL, to folder: URL) async throws -> URL {
        let files = FileManager.default
        let mount = mountPoint(in: folder)
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        guard await run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path]) else {
            throw Problem.diskImage
        }
        let app = folder.appendingPathComponent("Perch.app", isDirectory: true)
        let copied = Result { try files.copyItem(at: mount.appendingPathComponent("Perch.app"), to: app) }
        await detach(mount)
        try? files.removeItem(at: mount)
        guard case .success = copied else { throw Problem.diskImage }
        return app
    }

    private static func run(_ tool: String, _ arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: Checking it

    /// Whether `app` is an intact Perch of `version` that this Mac can run.
    static func check(_ app: URL, version: String, bundleID: String) throws {
        // Read from the file: a Bundle would remember what was there before.
        let info = try? PropertyListSerialization.propertyList(
            from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil
        ) as? [String: Any]
        guard let info, info["CFBundleIdentifier"] as? String == bundleID else { throw Problem.notPerch }
        guard info["CFBundleShortVersionString"] as? String == version else { throw Problem.wrongVersion }
        if let minimum = info["LSMinimumSystemVersion"] as? String, UpdateChecker.isNewer(minimum, than: systemVersion) {
            throw Problem.needsNewerMac
        }
        guard Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: architecture)) == true else {
            throw Problem.needsNewerMac
        }

        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw Problem.damaged }
    }

    private static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private static var architecture: Int {
        #if arch(arm64)
        NSBundleExecutableArchitectureARM64
        #else
        NSBundleExecutableArchitectureX86_64
        #endif
    }

    // MARK: Putting it in place

    /// Whether the app at `app` can be replaced: a real app bundle, in a folder you can change.
    /// Not while it runs from the disk image, or from where macOS puts an app it doesn't trust yet.
    static func canReplace(_ app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        guard app.pathExtension == "app", !path.contains("/AppTranslocation/") else { return false }
        let files = FileManager.default
        return files.isWritableFile(atPath: path) && files.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
    }

    /// Swaps `new` in for `app`, both or neither: if it fails, `app` is still there as it was.
    static func replace(_ app: URL, with new: URL) throws {
        let files = FileManager.default
        do {
            // On the same disk as the app, so the swap itself is a rename.
            let near = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? files.removeItem(at: near) }
            let staged = near.appendingPathComponent(app.lastPathComponent)
            try files.copyItem(at: new, to: staged)
            _ = try files.replaceItemAt(app, withItemAt: staged, options: .usingNewMetadataOnly)
        } catch {
            debugLog(.updates, "replacing failed", ["error": .error(error)])
            throw Problem.cantReplace
        }
    }

    /// Opens an app once a process is gone, and not before: that would only bring the old one
    /// forward. Quitting may take a while, when it asks for your password to let the Mac sleep
    /// again, so it gives up after an hour.
    static let reopenScript = """
    n=0
    while kill -0 "$1" 2>/dev/null; do
      [ $n -lt 18000 ] || exit 1
      sleep 0.2
      n=$((n+1))
    done
    exec "$3" "$2"
    """

    /// Opens `app` once this process is gone. Two can't run at a time.
    static func reopenAfterQuitting(
        _ app: URL, process pid: Int32 = ProcessInfo.processInfo.processIdentifier, with opener: String = "/usr/bin/open"
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument, never part of the script.
        process.arguments = ["-c", reopenScript, "sh", String(pid), app.path, opener]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
