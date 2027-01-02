import Foundation

public struct AgentControlSocketCandidate: Sendable, Equatable {
    public let channel: AgentControlChannel
    public let url: URL

    public init(channel: AgentControlChannel, url: URL) {
        self.channel = channel
        self.url = url
    }
}

public enum AgentControlPaths {
    public static let releaseBundleID = "com.sauravsz.szcast"
    public static let devBundleID = "com.sauravsz.szcast.dev"
    public static let directoryName = "AgentControl"
    public static let socketFileName = "ctl.sock"
    public static let auditFileName = "audit.jsonl"
    /// macOS `sockaddr_un.sun_path` holds 104 bytes including the trailing NUL byte.
    public static let maxSocketPathBytes = 103

    public enum PathError: Error, Sendable, Equatable {
        case emptyConfigDirectory
        case socketPathTooLong(path: String, byteCount: Int, limit: Int)
    }

    public static func bundleIdentifier(for channel: AgentControlChannel) -> String {
        switch channel {
        case .release: releaseBundleID
        case .dev: devBundleID
        }
    }

    public static func socketDirectory(
        for channel: AgentControlChannel,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        configDirectoryOverride: String? = nil
    ) -> URL {
        if let override = configDirectoryOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent(directoryName, isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(bundleIdentifier(for: channel), isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    public static func validateSocketPath(_ path: String) throws {
        let byteCount = path.utf8.count
        guard byteCount <= maxSocketPathBytes else {
            throw PathError.socketPathTooLong(path: path, byteCount: byteCount, limit: maxSocketPathBytes)
        }
    }

    public static func socketURL(
        for channel: AgentControlChannel,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        configDirectoryOverride: String? = nil
    ) throws -> URL {
        if let rawOverride = configDirectoryOverride,
           rawOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PathError.emptyConfigDirectory
        }
        let url = socketDirectory(
            for: channel,
            homeDirectory: homeDirectory,
            configDirectoryOverride: configDirectoryOverride
        ).appendingPathComponent(socketFileName, isDirectory: false)
        try validateSocketPath(url.path)
        return url
    }

    public static func auditLogURL(
        for channel: AgentControlChannel,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        configDirectoryOverride: String? = nil
    ) -> URL {
        socketDirectory(
            for: channel,
            homeDirectory: homeDirectory,
            configDirectoryOverride: configDirectoryOverride
        ).appendingPathComponent(auditFileName, isDirectory: false)
    }

    /// Resolves ordered socket candidates for `--channel auto|release|dev`.
    public static func resolvedCandidates(
        requested: AgentControlChannelSelection = .auto,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [AgentControlSocketCandidate] {
        let configOverride = environment["SZCAST_CONFIG_DIR"]
        if let rawOverride = configOverride,
           rawOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PathError.emptyConfigDirectory
        }

        let effectiveSelection: AgentControlChannelSelection
        if requested != .auto {
            effectiveSelection = requested
        } else if let envChannel = environment["SZCAST_CHANNEL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            let parsed = AgentControlChannelSelection(rawValue: envChannel) {
            effectiveSelection = parsed
        } else {
            effectiveSelection = .auto
        }

        if let override = configOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            let channel: AgentControlChannel = effectiveSelection == .dev ? .dev : .release
            let url = try socketURL(for: channel, homeDirectory: homeDirectory, configDirectoryOverride: override)
            return [AgentControlSocketCandidate(channel: channel, url: url)]
        }

        switch effectiveSelection {
        case .release:
            return [
                AgentControlSocketCandidate(
                    channel: .release,
                    url: try socketURL(for: .release, homeDirectory: homeDirectory)
                )
            ]
        case .dev:
            return [
                AgentControlSocketCandidate(
                    channel: .dev,
                    url: try socketURL(for: .dev, homeDirectory: homeDirectory)
                )
            ]
        case .auto:
            return [
                AgentControlSocketCandidate(
                    channel: .release,
                    url: try socketURL(for: .release, homeDirectory: homeDirectory)
                ),
                AgentControlSocketCandidate(
                    channel: .dev,
                    url: try socketURL(for: .dev, homeDirectory: homeDirectory)
                )
            ]
        }
    }
}
