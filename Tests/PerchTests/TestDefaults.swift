import Foundation

extension UserDefaults {
    /// Empty settings of its own for a test, kept in the temporary folder. A plain suite name would
    /// leave a file in ~/Library/Preferences every time.
    static func forTest() -> UserDefaults {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("perch-tests")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return UserDefaults(suiteName: folder.appendingPathComponent(UUID().uuidString).path)!
    }
}
