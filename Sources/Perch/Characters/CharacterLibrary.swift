import Foundation
import Observation

/// The characters in `~/.perch/characters`, read again as soon as a file there changes, so you
/// watch yours change while Claude works on it.
@MainActor
@Observable
final class CharacterLibrary {
    nonisolated static let directory = ClaudeCodeIntegration.perchDirectory.appendingPathComponent("characters")

    /// By file name without ".json", which is what settings refer to.
    private(set) var packs: [String: CharacterPack] = [:]
    @ObservationIgnored private var sources: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    var names: [String] { packs.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func start() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        reload()
    }

    /// A file that's broken, or gone for a moment while it's saved, keeps the drawing it had.
    func reload() {
        let files = Self.files()
        var read: [String: CharacterPack] = [:]
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            if let pack = (try? Data(contentsOf: file)).flatMap({ try? CharacterPack(data: $0) }) ?? packs[name] { read[name] = pack }
        }
        if read != packs { packs = read }
        watch([Self.directory] + files)
    }

    nonisolated static func files(in directory: URL = directory) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && isName($0.deletingPathExtension().lastPathComponent) }
    }

    /// Letters, digits, "-" and "_": a name also goes on a command line.
    nonisolated static func isName(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil && !["owls", "dots"].contains(name.lowercased())
    }

    /// The folder for files coming and going, each file for one written in place.
    private func watch(_ urls: [URL]) {
        sources.forEach { $0.cancel() }
        sources = urls.compactMap { url in
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .extend], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reloadSoon() } }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }
    }

    private func reloadSoon() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }
}
