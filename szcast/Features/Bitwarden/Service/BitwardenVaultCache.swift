import Foundation

/// Persists Bitwarden's encrypted `/api/sync` response in an owner-only `0600` file for offline unlock.
struct BitwardenVaultCache: Sendable {
    struct CachedSync: Sendable {
        let syncData: Data
        let savedAt: Date
    }

    private struct Envelope: Codable {
        let version: Int
        let savedAt: Date
        let syncDataBase64: String
    }

    let directoryURL: URL

    init(directoryURL: URL = AppPaths.applicationSupport().appending(path: "Bitwarden", directoryHint: .isDirectory)) {
        self.directoryURL = directoryURL
    }

    var cacheFileURL: URL {
        directoryURL.appending(path: "vault-cache.json", directoryHint: .notDirectory)
    }

    var hasCache: Bool {
        FileManager.default.fileExists(atPath: cacheFileURL.path)
    }

    func save(syncData: Data, savedAt: Date = Date()) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)

        let envelope = Envelope(
            version: 1,
            savedAt: savedAt,
            syncDataBase64: syncData.base64EncodedString())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(envelope)
        try encoded.write(to: cacheFileURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheFileURL.path)
    }

    func load() throws -> CachedSync? {
        guard hasCache else { return nil }
        let raw = try Data(contentsOf: cacheFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(Envelope.self, from: raw)
        guard let syncData = Data(base64Encoded: envelope.syncDataBase64) else {
            throw BitwardenError.cryptoFailed("Corrupt Bitwarden offline vault cache.")
        }
        return CachedSync(syncData: syncData, savedAt: envelope.savedAt)
    }

    func clear() {
        let fm = FileManager.default
        if fm.fileExists(atPath: cacheFileURL.path) {
            try? fm.removeItem(at: cacheFileURL)
        }
    }
}
