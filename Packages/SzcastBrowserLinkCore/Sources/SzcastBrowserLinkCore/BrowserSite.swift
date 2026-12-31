import Foundation

/// A user-visible search hint, never evidence of a site's identity or authority to release data.
public struct BrowserSite: Sendable {
    public let hostname: String

    public init?(_ hostname: String) {
        let labels = hostname.split(separator: ".", omittingEmptySubsequences: false)
        guard hostname.utf8.count <= 253, labels.count >= 2,
            let suffix = labels.last, suffix.utf8.contains(where: { (97...122).contains($0) }),
            labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            })
        else { return nil }
        self.hostname = hostname
    }

    public init?(website: String) {
        let text = website.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0.isNewline }),
            !text.contains("\\"), !text.contains("@"), !text.hasPrefix("//")
        else { return nil }
        let url = text.contains("://") ? text : "https://" + text
        guard let parts = URLComponents(string: url), parts.scheme?.lowercased() == "https",
            parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
            let host = parts.url?.host(percentEncoded: true)?.lowercased()
        else { return nil }
        self.init(host)
    }

    public func link(scheme: String) -> URL? {
        URL(string: "\(scheme)://browser-site/\(hostname)")
    }

    public init?(link: URL, scheme: String) {
        guard let site = BrowserSite(link.lastPathComponent),
            site.link(scheme: scheme)?.absoluteString == link.absoluteString
        else { return nil }
        self = site
    }
}

/// Separate from both the vault and the settings mirror. Never stores a full URL.
public struct BrowserSiteList: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("websites.json") }
    public var socketURL: URL { directory.appendingPathComponent("bl.sock") }

    public init?(bundleID: String?) {
        guard let bundleID, ["com.sauravsz.szcast", "com.sauravsz.szcast.dev"].contains(bundleID),
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        directory = support.appendingPathComponent(bundleID).appendingPathComponent("BrowserLink")
    }

    public static func parse(_ text: String) -> [String]? {
        var result = Set<String>()
        for line in text.split(whereSeparator: { $0.isNewline }) {
            if line.allSatisfy({ $0.isWhitespace }) { continue }
            guard let site = BrowserSite(website: String(line)) else { return nil }
            result.insert(site.hostname)
            guard result.count <= 128 else { return nil }
        }
        return result.sorted()
    }

    public func read() throws -> [String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        let names = try JSONDecoder().decode([String].self, from: data)
        guard names.count <= 128, names.allSatisfy({ BrowserSite($0) != nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return names
    }

    public func save(_ names: [String]) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(names).write(to: file, options: .atomic)
    }
}
