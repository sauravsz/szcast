import Foundation

/// The store version and source provenance of each installed extension.
@MainActor
final class ExtensionVersionStore {
    enum SourceKind: String, Codable, Equatable, Sendable {
        case store
        case github
        case localUnverified
        case raycastImport
        case legacyUnverified
    }

    struct Entry: Codable, Equatable, Sendable {
        /// Nil until a check adopts the store's (for Store entries only).
        var commitSHA: String?
        var sourceKind: SourceKind
        var sourceHandle: String?
        var listingID: String?
        var githubPath: String?
        var githubRef: String?

        init(
            commitSHA: String? = nil,
            sourceKind: SourceKind = .store,
            sourceHandle: String? = nil,
            listingID: String? = nil,
            githubPath: String? = nil,
            githubRef: String? = nil
        ) {
            self.commitSHA = commitSHA
            self.sourceKind = sourceKind
            self.sourceHandle = sourceHandle
            self.listingID = listingID
            self.githubPath = githubPath
            self.githubRef = githubRef
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            commitSHA = try container.decodeIfPresent(String.self, forKey: .commitSHA)
            // Legacy entries lacking sourceKind fail closed rather than assuming Store provenance.
            sourceKind =
                try container.decodeIfPresent(SourceKind.self, forKey: .sourceKind)
                ?? .legacyUnverified
            sourceHandle = try container.decodeIfPresent(String.self, forKey: .sourceHandle)
            listingID = try container.decodeIfPresent(String.self, forKey: .listingID)
            githubPath = try container.decodeIfPresent(String.self, forKey: .githubPath)
            githubRef = try container.decodeIfPresent(String.self, forKey: .githubRef)
        }
    }

    private let fileURL: URL
    private var entries: [String: Entry]
    private var canWrite = true

    init(fileURL: URL) {
        self.fileURL = fileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = [:]
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(Int(Date().timeIntervalSince1970))")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
            canWrite = false
            entries = [:]
            return
        }
        entries = decoded
    }

    /// Names eligible for Store update tracking (only Store-sourced entries).
    var tracked: Set<String> {
        Set(entries.compactMap { $0.value.sourceKind == .store ? $0.key : nil })
    }

    func provenance(for name: String) -> Entry? {
        entries[name]
    }

    func record(
        _ commitSHA: String?,
        for name: String,
        sourceKind: SourceKind = .store,
        sourceHandle: String? = nil,
        listingID: String? = nil,
        githubPath: String? = nil,
        githubRef: String? = nil
    ) {
        update {
            $0[name] = Entry(
                commitSHA: commitSHA,
                sourceKind: sourceKind,
                sourceHandle: sourceHandle,
                listingID: listingID,
                githubPath: githubPath,
                githubRef: githubRef)
        }
    }

    func forget(_ name: String) {
        update { $0[name] = nil }
    }

    /// What Store-sourced installs are behind. Non-Store entries never adopt Store updates.
    func reconcile(with latest: [ExtensionListing]) -> [ExtensionListing] {
        var behind: [ExtensionListing] = []
        update { entries in
            for listing in latest {
                guard let entry = entries[listing.name],
                    entry.sourceKind == .store,
                    let latestSHA = listing.commitSHA
                else {
                    continue
                }
                if let installedSHA = entry.commitSHA {
                    if installedSHA != latestSHA { behind.append(listing) }
                } else {
                    entries[listing.name] = Entry(
                        commitSHA: latestSHA,
                        sourceKind: .store,
                        sourceHandle: entry.sourceHandle,
                        listingID: entry.listingID ?? listing.id)
                }
            }
        }
        return behind
    }

    private func update(_ body: (inout [String: Entry]) -> Void) {
        guard canWrite else { return }
        var next = entries
        body(&next)
        guard next != entries else { return }
        entries = next
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
