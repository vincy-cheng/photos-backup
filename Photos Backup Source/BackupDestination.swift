import CryptoKit
import Foundation

struct BackupDestination: Codable {
    private static let preferencesKey = "backupDestination"
    static let initialFolder = FileManager.default.homeDirectory(forUser: NSUserName())?
        .appendingPathComponent("Documents", isDirectory: true) ?? URL.documentsDirectory

    let bookmark: Data
    let path: String
    let volumeUUID: String?

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let saved = defaults.data(forKey: preferencesKey) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: saved)
    }

    func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.preferencesKey)
    }

    init(bookmark: Data, folder: URL) throws {
        self.init(bookmark: bookmark, path: folder.standardizedFileURL.path, volumeUUID: try Self.volume(for: folder))
    }

    private init(bookmark: Data, path: String, volumeUUID: String?) {
        self.bookmark = bookmark
        self.path = path
        self.volumeUUID = volumeUUID
    }

    func refreshed(bookmark: Data) -> Self {
        Self(bookmark: bookmark, path: path, volumeUUID: volumeUUID)
    }

    func validate(_ folder: URL) throws {
        guard folder.standardizedFileURL.path == path,
              try Self.volume(for: folder) == volumeUUID else {
            throw BackupError("The backup folder moved or the drive changed. Choose the backup folder again.")
        }
    }

    private static func volume(for folder: URL) throws -> String? {
        let current = URL(fileURLWithPath: folder.path, isDirectory: true)
        let values = try current.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeUUIDStringKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw BackupError("Choose an available backup folder.")
        }
        return values.volumeUUIDString?.uppercased()
    }

    var indexFilename: String {
        let identity = Data([volumeUUID ?? "", path].joined(separator: "\u{0}").utf8)
        let hash = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        return "contents-v1-\(hash).json"
    }
}
