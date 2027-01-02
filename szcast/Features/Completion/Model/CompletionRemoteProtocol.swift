import Foundation

/// A launcher can inherit another pane's targeting variables. Never forward them to Rex.
enum CompletionProcessEnvironment: Equatable, Sendable {
    case inherited, rex

    func applying(to values: [String: String]) -> [String: String] {
        switch self {
        case .inherited: values
        case .rex: values.filter { !$0.key.hasPrefix("REX_") }
        }
    }
}

/// Single authoritative `rex` binary lookup shared by routing, CWD resolution, and launcher actions.
/// Prefers the bundled Rex Server executable before `PATH` and standard Homebrew/system locations.
enum RexExecutableLocator {
    static let bundledRelativePath =
        "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/"
        + "Rex Server.app/Contents/MacOS/rex"

    static func bundledPath(homeDirectory: String) -> String {
        let base = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        return "\(base)/\(bundledRelativePath)"
    }

    static func resolve(
        homeDirectory: String,
        environment: [String: String],
        isExecutable: (String) -> Bool
    ) -> String? {
        var candidates: [String] = [bundledPath(homeDirectory: homeDirectory)]
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append("\(dir)/rex")
            }
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/rex",
            "/usr/local/bin/rex",
            "/usr/bin/rex"
        ])

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if isExecutable(path) {
                return path
            }
        }
        return nil
    }
}

/// Only a confirmed local pane may use laptop paths, providers or a pinned project.
enum RexPaneRoute: Equatable, Sendable {
    case local
    case remote(SSHRemoteSessionSpec)
    case unavailable

    var sshSpec: SSHRemoteSessionSpec? {
        if case .remote(let spec) = self { return spec }
        return nil
    }
}

/// Parsed metadata describing the focused Rex terminal pane.
struct RexRemotePaneContext: Equatable, Sendable {
    let serverName: String?
    let serverAddress: String?
    // Keep the reported CWD for remote helpers. Only local resolution may check candidates on disk.
    let cwdCandidates: [String]
    var cwd: String? { cwdCandidates.first }
    let foregroundArgs: [String]?
    let hasRemoteMetadata: Bool

    func route(mappings: [RexHostMapping]) -> RexPaneRoute {
        for candidate in [serverName, serverAddress].compactMap({ $0 }) {
            if let mapping = RexHostMapping.match(server: candidate, in: mappings) {
                let tokens = mapping.ssh.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if let spec = CompletionRemoteProtocol.classifySSHSession(args: tokens).spec {
                    return .remote(spec)
                }
            }
        }
        guard !hasRemoteMetadata else { return .unavailable }
        if let args = foregroundArgs, let session = CompletionRemoteProtocol.classifyRexForeground(args: args) {
            guard let spec = session.spec else { return .unavailable }
            return .remote(spec)
        }
        if let cwd, cwd.hasPrefix("file://"), let host = URL(string: cwd)?.host,
            !host.isEmpty, host.lowercased() != "localhost"
        {
            return .unavailable
        }
        return cwd != nil || foregroundArgs != nil ? .local : .unavailable
    }

    /// Parses Rex `block call process` JSON output for server identity, CWD, and foreground argv.
    static func parse(from data: Data) -> RexRemotePaneContext? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let serverObj = obj["server"] as? [String: Any]
        let remoteObj = obj["remote"] as? [String: Any]

        let serverName = firstNonEmptyString([
            obj["server_name"] as? String,
            serverObj?["name"] as? String,
            remoteObj?["name"] as? String,
            obj["server"] as? String,
            obj["remote"] as? String
        ])
        let serverAddress = firstNonEmptyString([
            obj["server_address"] as? String,
            obj["address"] as? String,
            serverObj?["address"] as? String,
            serverObj?["url"] as? String,
            serverObj?["host"] as? String,
            remoteObj?["address"] as? String,
            remoteObj?["host"] as? String
        ])

        var candidates: [String?] = []
        var fgArgs: [String]?
        if let fg = obj["foreground"] as? [String: Any] {
            candidates.append(fg["cwd"] as? String)
            if let argv = fg["argv"] as? [String], !argv.isEmpty {
                fgArgs = argv
            } else if let args = fg["args"] as? [String], !args.isEmpty {
                fgArgs = args
            } else if let command = firstNonEmptyString([fg["command"] as? String]) {
                fgArgs = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            }
        }
        if let ancestors = obj["ancestors"] as? [[String: Any]] {
            candidates.append(contentsOf: ancestors.map { $0["cwd"] as? String })
        }
        candidates.append((obj["child"] as? [String: Any])?["cwd"] as? String)
        candidates.append(obj["pwd"] as? String)

        return RexRemotePaneContext(
            serverName: serverName,
            serverAddress: serverAddress,
            cwdCandidates: candidates.compactMap { firstNonEmptyString([$0]) },
            foregroundArgs: fgArgs,
            hasRemoteMetadata: serverName != nil || serverAddress != nil || remoteObj != nil
                || serverObj != nil || (obj["remote"] as? Bool) == true)
    }

    private static func firstNonEmptyString(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                !trimmed.isEmpty
            {
                return trimmed
            }
        }
        return nil
    }
}

/// Validated direct passwordless SSH destination extracted from terminal foreground arguments.
struct SSHRemoteSessionSpec: Equatable, Sendable {
    let destination: String
    let user: String?
    let host: String
    let port: Int?
    let identityFile: String?

    /// Lowercase cache key incorporating user, host, and optional port.
    var normalizedHostKey: String {
        let lowerHost = host.lowercased()
        let userPrefix = user.map { "\($0.lowercased())@" } ?? ""
        if let port {
            return "\(userPrefix)\(lowerHost):\(port)"
        }
        return "\(userPrefix)\(lowerHost)"
    }
}

/// Specific reason an SSH command line was rejected from direct remote helper execution.
enum SSHRejectionReason: Error, Equatable, Sendable {
    case emptyArgs
    case unsupportedCommand(String)
    case missingDestination
    case jumpHost
    case proxyCommand
    case controlMultiplexing
    case tunnelOrForwarding
    case nestedMultiHopSSH
    case nonInteractiveRemoteCommand
    case invalidHostToken(String)
    case invalidUserToken(String)
    case invalidPort(String)
    case unsupportedOption(String)
}

/// Result of classifying a terminal command line for direct passwordless SSH eligibility.
enum SSHSessionClassification: Equatable, Sendable {
    case accepted(SSHRemoteSessionSpec)
    case rejected(SSHRejectionReason)

    var spec: SSHRemoteSessionSpec? {
        if case .accepted(let spec) = self { return spec }
        return nil
    }
}

/// Maps a Rex server name, address, or URL host to a direct SSH destination.
struct RexHostMapping: Equatable, Codable, Sendable {
    let server: String
    let ssh: String

    /// Returns true if `serverQuery` matches this mapping exactly, case-insensitively, or after URL normalization.
    func matches(serverQuery: String) -> Bool {
        let normalizedQuery = Self.normalizeEndpoint(serverQuery)
        let normalizedTarget = Self.normalizeEndpoint(server)
        guard let normalizedQuery, let normalizedTarget else { return false }
        if normalizedQuery.host != normalizedTarget.host {
            return false
        }
        if let qPort = normalizedQuery.port, let tPort = normalizedTarget.port {
            return qPort == tPort
        }
        return true
    }

    /// Selects the highest-priority matching mapping: exact, case-insensitive, host+port, then host-only.
    static func match(server: String, in mappings: [RexHostMapping]) -> RexHostMapping? {
        let trimmedQuery = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return nil }

        if let exact = mappings.first(where: {
            $0.server.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedQuery
        }) {
            return exact
        }
        if let caseInsensitive = mappings.first(where: {
            $0.server.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(trimmedQuery) == .orderedSame
        }) {
            return caseInsensitive
        }

        guard let queryEndpoint = normalizeEndpoint(trimmedQuery) else { return nil }

        if let queryPort = queryEndpoint.port,
            let exactPort = mappings.first(where: { mapping in
                guard let target = normalizeEndpoint(mapping.server) else { return false }
                return target.host == queryEndpoint.host && target.port == queryPort
            })
        {
            return exactPort
        }

        return mappings.first(where: { mapping in
            guard let target = normalizeEndpoint(mapping.server) else { return false }
            guard target.host == queryEndpoint.host else { return false }
            if let qPort = queryEndpoint.port, let tPort = target.port {
                return qPort == tPort
            }
            return true
        })
    }

    struct NormalizedEndpoint: Equatable, Sendable {
        let host: String
        let port: Int?
    }

    /// Strips URL schemes, userinfo, paths, queries, trailing dots, and IPv6 brackets into lowercase host + optional port.
    static func normalizeEndpoint(_ raw: String) -> NormalizedEndpoint? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }

        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
        }
        for delimiter in ["/", "?", "#"] {
            if let idx = value.firstIndex(of: Character(delimiter)) {
                value = String(value[..<idx])
            }
        }
        if let atIdx = value.lastIndex(of: "@") {
            value = String(value[value.index(after: atIdx)...])
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        var hostPart = value
        var portPart: Int?

        if value.hasPrefix("[") {
            guard let closeIdx = value.firstIndex(of: "]") else { return nil }
            hostPart = String(value[value.index(after: value.startIndex)..<closeIdx])
            let remainder = value[value.index(after: closeIdx)...]
            if remainder.hasPrefix(":") {
                let portStr = String(remainder.dropFirst())
                guard let parsedPort = Int(portStr), (1...65_535).contains(parsedPort) else {
                    return nil
                }
                portPart = parsedPort
            } else if !remainder.isEmpty {
                return nil
            }
        } else {
            let colonCount = value.filter { $0 == ":" }.count
            if colonCount == 1, let colonIdx = value.firstIndex(of: ":") {
                let candidatePort = String(value[value.index(after: colonIdx)...])
                if let parsedPort = Int(candidatePort), (1...65_535).contains(parsedPort) {
                    hostPart = String(value[..<colonIdx])
                    portPart = parsedPort
                } else {
                    return nil
                }
            }
        }

        while hostPart.hasSuffix(".") {
            hostPart.removeLast()
        }
        hostPart = hostPart.lowercased()
        guard !hostPart.isEmpty,
            !hostPart.contains(where: { $0.isWhitespace })
        else { return nil }

        return NormalizedEndpoint(host: hostPart, port: portPart)
    }
}

/// Request sent to the on-demand remote macOS completion helper over stdin as JSON.
struct CompletionRemoteRequest: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Equatable, Sendable {
        case scan
        case path
        case liveProvider = "live_provider"
    }

    let version: Int
    let cwd: String?
    let query: String
    let mode: Mode
    let allowedSources: [String]?
    let maxItems: Int
    let maxBranchAgeDays: Int?
    let fileInsertionMode: String?
    let caseSensitive: Bool
    let customProviderID: String?
    let appBundleID: String?
    let appName: String?

    init(
        version: Int = CompletionRemoteProtocol.protocolVersion,
        cwd: String? = nil,
        query: String = "",
        mode: Mode = .scan,
        allowedSources: [String]? = nil,
        maxItems: Int = CompletionRemoteProtocol.maxItemsPerResponse,
        maxBranchAgeDays: Int? = nil,
        fileInsertionMode: String? = nil,
        caseSensitive: Bool = false,
        customProviderID: String? = nil,
        appBundleID: String? = nil,
        appName: String? = nil
    ) {
        self.version = version
        self.cwd = cwd
        self.query = query
        self.mode = mode
        self.allowedSources = allowedSources
        self.maxItems = max(1, min(maxItems, CompletionRemoteProtocol.maxItemsPerResponse))
        self.maxBranchAgeDays = maxBranchAgeDays
        self.fileInsertionMode = fileInsertionMode
        self.caseSensitive = caseSensitive
        self.customProviderID = customProviderID
        self.appBundleID = appBundleID
        self.appName = appName
    }
}

/// Lightweight metadata describing a remote custom provider (never executes remote commands locally).
struct CompletionRemoteProviderMeta: Codable, Equatable, Sendable {
    let id: String
    let label: String?
    let mode: String?
    let scope: String?
    let badge: String?
    let description: String?
    let emptyHint: String?
}

/// Remote `.local` project configuration summary returned by the remote helper.
struct CompletionRemoteProjectConfig: Codable, Equatable, Sendable {
    let providers: [String]?
    let maxBranchAgeDays: Int?
    let caseSensitive: Bool?
    let includePaths: [String]?
    let customProviders: [CompletionRemoteProviderMeta]?
    let warnings: [String]?
}

/// Serializable completion item emitted by the remote macOS helper.
struct CompletionRemoteItem: Codable, Equatable, Sendable {
    let id: String
    let source: String
    let kind: String
    let key: String
    let label: String
    let expansion: String?
    let url: String?
    let description: String?
    let detail: String?
    let badge: String?
    let cursorOffsetFromEnd: Int?
    let filePath: String?

    init(
        id: String,
        source: String,
        kind: String,
        key: String,
        label: String,
        expansion: String? = nil,
        url: String? = nil,
        description: String? = nil,
        detail: String? = nil,
        badge: String? = nil,
        cursorOffsetFromEnd: Int? = nil,
        filePath: String? = nil
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.key = key
        self.label = label
        self.expansion = expansion
        self.url = url
        self.description = description
        self.detail = detail
        self.badge = badge
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
        self.filePath = filePath
    }
}

/// Status code reported by the remote helper or local SSH session wrapper.
enum CompletionRemoteResponseStatus: String, Codable, Equatable, Sendable {
    case ok
    case error
    case authDenied = "auth_denied"
    case helperMissing = "helper_missing"
    case helperOutdated = "helper_outdated"
    case timeout
    case unreachable
    case invalidProtocol = "invalid_protocol"
}

/// Versioned JSON response returned by the remote macOS helper over stdout.
struct CompletionRemoteResponse: Codable, Equatable, Sendable {
    let version: Int
    let status: CompletionRemoteResponseStatus
    let host: String?
    let cwd: String?
    let projectRoot: String?
    let items: [CompletionRemoteItem]
    let repoFiles: [String]
    let projectConfig: CompletionRemoteProjectConfig?
    let warnings: [String]
    let error: String?

    init(
        version: Int = CompletionRemoteProtocol.protocolVersion,
        status: CompletionRemoteResponseStatus,
        host: String? = nil,
        cwd: String? = nil,
        projectRoot: String? = nil,
        items: [CompletionRemoteItem] = [],
        repoFiles: [String] = [],
        projectConfig: CompletionRemoteProjectConfig? = nil,
        warnings: [String] = [],
        error: String? = nil
    ) {
        self.version = version
        self.status = status
        self.host = host
        self.cwd = cwd
        self.projectRoot = projectRoot
        self.items = items
        self.repoFiles = repoFiles
        self.projectConfig = projectConfig
        self.warnings = warnings
        self.error = error
    }
}

/// Protocol decoding/validation error when exchanging payloads with the remote helper.
enum CompletionRemoteProtocolError: LocalizedError, Equatable, Sendable {
    case emptyResponse
    case oversizedResponse(Int)
    case malformedJSON(String)
    case versionMismatch(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case .emptyResponse:
            "Remote helper returned an empty response."
        case .oversizedResponse(let bytes):
            "Remote helper response exceeded maximum size (\(bytes) bytes)."
        case .malformedJSON(let reason):
            "Remote helper returned malformed JSON: \(reason)"
        case .versionMismatch(let expected, let actual):
            "Remote helper protocol mismatch (expected v\(expected), got v\(actual))."
        }
    }
}

/// Delivery strategy for inserting completions into Rex / Claude Code prompts.
enum CompletionRexDeliveryMode: String, Equatable, Sendable {
    case typedText = "typed_text"
    case paste
}

/// Pure classifier, config matcher, and versioned JSON codec for SSH remote completion sessions.
enum CompletionRemoteProtocol {
    static let protocolVersion = 1
    static let maxResponseBytes = 2 * 1024 * 1024
    static let maxItemsPerResponse = 1_000
    static let defaultConnectTimeoutSeconds = 3
    static let defaultRequestTimeoutSeconds: TimeInterval = 5.0
    static let remoteHelperRelativePath = ".local/share/szcast/completion-agent/helper"

    static let remoteHelperInvocationCommand =
        "test -x \"$HOME/\(remoteHelperRelativePath)\" && exec \"$HOME/\(remoteHelperRelativePath)\" || exit 127"

    private static let blockedRemoteURLSchemes: Set<String> = [
        "file",
        "javascript",
        "data",
        "vbscript",
        "applescript",
        "shell"
    ]

    private static let unsupportedBinaries: Set<String> = [
        "mosh", "mosh-client", "et", "eternal-terminal", "autossh", "sshpass", "telnet", "slogin", "rsh"
    ]

    private static let multiHopCommandNames: Set<String> = [
        "ssh", "mosh", "mosh-client", "et", "eternal-terminal", "autossh", "sshpass"
    ]

    private static let benignBoolShortFlags: Set<Character> = [
        "4", "6", "A", "a", "C", "g", "G", "K", "k", "n", "q", "s", "T", "t", "V", "v", "X", "x", "Y", "y"
    ]

    private static let benignValueShortFlags: Set<Character> = [
        "b", "c", "e", "m"
    ]

    private static let rejectedTunnelShortFlags: Set<Character> = [
        "W", "L", "R", "D", "w", "N", "f"
    ]

    private static let rejectedMuxShortFlags: Set<Character> = [
        "M", "S", "O"
    ]

    private static let benignSSHConfigOptions: Set<String> = [
        "batchmode",
        "connecttimeout",
        "connectionattempts",
        "serveraliveinterval",
        "serveralivecountmax",
        "stricthostkeychecking",
        "hashknownhosts",
        "compression",
        "tcpkeepalive",
        "pubkeyauthentication",
        "passwordauthentication",
        "kbdinteractiveauthentication",
        "challengeresponseauthentication",
        "identitiesonly",
        "forwardagent",
        "forwardx11",
        "requesttty",
        "exitonforwardfailure",
        "loglevel",
        "sendenv",
        "setenv",
        "userknownhostsfile",
        "globalknownhostsfile",
        "preferredauthentications",
        "numberofpasswordprompts"
    ]

    // MARK: - SSH Command-Line Classifier

    /// Unlike mappings, foreground argv must name a known remote executable. A shell name is not a host.
    fileprivate static func classifyRexForeground(args: [String]) -> SSHSessionClassification? {
        guard let first = args.first else { return nil }
        let executable = basename(of: first).lowercased()
        guard executable == "ssh" || unsupportedBinaries.contains(executable) else { return nil }
        return classifySSHSession(args: args)
    }

    /// Classifies `args` (with or without leading executable name) for direct passwordless SSH eligibility.
    static func classifySSHSession(args: [String]) -> SSHSessionClassification {
        guard !args.isEmpty else { return .rejected(.emptyArgs) }

        var index = 0
        let first = args[0]
        let firstBase = basename(of: first).lowercased()

        if firstBase == "ssh" {
            index = 1
        } else if unsupportedBinaries.contains(firstBase) {
            return .rejected(.unsupportedCommand(firstBase))
        } else if first.contains("/") && !first.hasPrefix("-") {
            return .rejected(.unsupportedCommand(firstBase))
        }

        var flagUser: String?
        var port: Int?
        var identityFile: String?
        var destinationToken: String?
        var endOfOptions = false

        while index < args.count {
            let arg = args[index]
            index += 1

            if endOfOptions || !arg.hasPrefix("-") || arg == "-" {
                if arg == "-" {
                    return .rejected(.invalidHostToken(arg))
                }
                destinationToken = arg
                break
            }

            if arg == "--" {
                endOfOptions = true
                continue
            }

            let flagParse = parseShortFlagSequence(
                arg: arg,
                args: args,
                nextIndex: &index,
                flagUser: &flagUser,
                port: &port,
                identityFile: &identityFile)
            if let rejection = flagParse {
                return .rejected(rejection)
            }
        }

        guard let rawDestination = destinationToken else {
            return .rejected(.missingDestination)
        }

        // OpenSSH treats every argument after the destination as a remote command.
        if index < args.count {
            let trailing = Array(args[index...])
            return .rejected(classifyRemoteCommand(trailing))
        }

        switch parseDestinationToken(rawDestination) {
        case .failure(let rejection):
            return .rejected(rejection)
        case .success(let parsed):
            let resolvedUser = parsed.user ?? flagUser
            if let user = resolvedUser, !isValidUserToken(user) {
                return .rejected(.invalidUserToken(user))
            }
            let canonicalDestination: String
            if let user = parsed.user {
                canonicalDestination = "\(user)@\(parsed.host)"
            } else if let flagUser {
                canonicalDestination = "\(flagUser)@\(parsed.host)"
            } else {
                canonicalDestination = parsed.host
            }
            return .accepted(
                SSHRemoteSessionSpec(
                    destination: canonicalDestination,
                    user: resolvedUser,
                    host: parsed.host,
                    port: port,
                    identityFile: identityFile))
        }
    }

    private static func parseShortFlagSequence(
        arg: String,
        args: [String],
        nextIndex: inout Int,
        flagUser: inout String?,
        port: inout Int?,
        identityFile: inout String?
    ) -> SSHRejectionReason? {
        let chars = Array(arg.dropFirst())
        guard !chars.isEmpty else { return .invalidHostToken(arg) }

        var pos = 0
        while pos < chars.count {
            let ch = chars[pos]
            pos += 1

            func consumeValue() -> String? {
                if pos < chars.count {
                    let attached = String(chars[pos...])
                    pos = chars.count
                    return attached
                }
                guard nextIndex < args.count else { return nil }
                let next = args[nextIndex]
                nextIndex += 1
                return next
            }

            if ch == "J" {
                return .jumpHost
            }
            if rejectedMuxShortFlags.contains(ch) {
                return .controlMultiplexing
            }
            if rejectedTunnelShortFlags.contains(ch) {
                return .tunnelOrForwarding
            }
            if ch == "l" {
                guard let value = consumeValue(), isValidUserToken(value) else {
                    return .invalidUserToken(arg)
                }
                flagUser = value
                continue
            }
            if ch == "p" {
                guard let value = consumeValue(),
                    let parsed = Int(value),
                    (1...65_535).contains(parsed)
                else {
                    return .invalidPort(arg)
                }
                port = parsed
                continue
            }
            if ch == "i" {
                guard let value = consumeValue(), isSafeOptionValue(value) else {
                    return .unsupportedOption("-i")
                }
                identityFile = value
                continue
            }
            if ch == "o" {
                guard let rawOption = consumeValue() else {
                    return .unsupportedOption("-o")
                }
                if let rejection = applySSHOption(
                    rawOption,
                    flagUser: &flagUser,
                    port: &port,
                    identityFile: &identityFile)
                {
                    return rejection
                }
                continue
            }
            if benignValueShortFlags.contains(ch) {
                guard let value = consumeValue(), isSafeOptionValue(value) else {
                    return .unsupportedOption("-\(ch)")
                }
                continue
            }
            if benignBoolShortFlags.contains(ch) {
                continue
            }
            return .unsupportedOption("-\(ch)")
        }
        return nil
    }

    private static func applySSHOption(
        _ rawOption: String,
        flagUser: inout String?,
        port: inout Int?,
        identityFile: inout String?
    ) -> SSHRejectionReason? {
        let trimmed = rawOption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isSafeOptionValue(trimmed) else {
            return .unsupportedOption("-o")
        }

        let key: String
        let value: String
        if let eqIdx = trimmed.firstIndex(of: "=") {
            key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            value = trimmed[trimmed.index(after: eqIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let wsIdx = trimmed.firstIndex(where: { $0.isWhitespace }) {
            key = trimmed[..<wsIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            value = trimmed[wsIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            key = trimmed.lowercased()
            value = ""
        }

        let lowerValue = value.lowercased()
        switch key {
        case "proxyjump":
            return lowerValue == "none" ? nil : .jumpHost
        case "proxycommand":
            return lowerValue == "none" ? nil : .proxyCommand
        case "controlmaster":
            return lowerValue == "no" ? nil : .controlMultiplexing
        case "controlpath":
            return lowerValue == "none" ? nil : .controlMultiplexing
        case "controlpersist":
            return (lowerValue == "no" || lowerValue == "0") ? nil : .controlMultiplexing
        case "tunnel", "localforward", "remoteforward", "dynamicforward":
            return (lowerValue == "no" || lowerValue == "none") ? nil : .tunnelOrForwarding
        case "user":
            guard isValidUserToken(value) else { return .invalidUserToken(value) }
            flagUser = value
            return nil
        case "port":
            guard let parsed = Int(value), (1...65_535).contains(parsed) else {
                return .invalidPort(value)
            }
            port = parsed
            return nil
        case "identityfile":
            guard isSafeOptionValue(value) else { return .unsupportedOption("-o identityfile") }
            identityFile = value
            return nil
        default:
            if benignSSHConfigOptions.contains(key), !value.isEmpty {
                return nil
            }
            return .unsupportedOption("-o \(key)")
        }
    }

    private static func classifyRemoteCommand(_ trailing: [String]) -> SSHRejectionReason {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ";|&()$`\"'"))
        for arg in trailing {
            let tokens = arg.components(separatedBy: separators).filter { !$0.isEmpty }
            for token in tokens {
                let name = basename(of: token).lowercased()
                if multiHopCommandNames.contains(name) {
                    return .nestedMultiHopSSH
                }
            }
        }
        return .nonInteractiveRemoteCommand
    }

    private static func parseDestinationToken(
        _ raw: String
    ) -> Result<(user: String?, host: String), SSHRejectionReason> {
        guard !raw.isEmpty,
            !raw.hasPrefix("-"),
            !raw.contains("/")
        else {
            return .failure(.invalidHostToken(raw))
        }

        let parts = raw.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count == 1 {
            let host = String(parts[0])
            guard !containsForbiddenHostCharacters(host), isValidHostToken(host) else {
                return .failure(.invalidHostToken(raw))
            }
            return .success((nil, host))
        }
        if parts.count == 2 {
            let user = String(parts[0])
            let host = String(parts[1])
            guard isValidUserToken(user) else { return .failure(.invalidUserToken(user)) }
            guard !containsForbiddenHostCharacters(host), isValidHostToken(host) else {
                return .failure(.invalidHostToken(raw))
            }
            return .success((user, host))
        }
        return .failure(.invalidHostToken(raw))
    }

    private static func isValidUserToken(_ user: String) -> Bool {
        guard !user.isEmpty, !user.hasPrefix("-"), user.count <= 64 else { return false }
        for scalar in user.unicodeScalars {
            let v = scalar.value
            let allowed = (0x61...0x7A).contains(v)
                || (0x41...0x5A).contains(v)
                || (0x30...0x39).contains(v)
                || v == 0x2E || v == 0x5F || v == 0x2D
            if !allowed { return false }
        }
        return true
    }

    private static func isValidHostToken(_ host: String) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("-"), host.count <= 253 else { return false }
        guard !containsForbiddenHostCharacters(host) else { return false }

        // Support bracketed IPv6 literals such as [::1] or [fe80::1%en0].
        if host.hasPrefix("[") || host.hasSuffix("]") {
            guard host.hasPrefix("["), host.hasSuffix("]"), host.count >= 4 else { return false }
            let inner = String(host.dropFirst().dropLast())
            guard inner.contains(":") else { return false }
            return inner.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (0x30...0x39).contains(v)
                    || (0x61...0x66).contains(v)
                    || (0x41...0x46).contains(v)
                    || v == 0x3A || v == 0x2E || v == 0x25
                    || (0x67...0x7A).contains(v)
                    || (0x47...0x5A).contains(v)
            }
        }

        if host.contains(":") {
            // Unbracketed IPv6 literal.
            guard host.filter({ $0 == ":" }).count >= 2 else { return false }
            return host.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (0x30...0x39).contains(v)
                    || (0x61...0x66).contains(v)
                    || (0x41...0x46).contains(v)
                    || v == 0x3A || v == 0x2E || v == 0x25
                    || (0x67...0x7A).contains(v)
                    || (0x47...0x5A).contains(v)
            }
        }

        return host.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (0x61...0x7A).contains(v)
                || (0x41...0x5A).contains(v)
                || (0x30...0x39).contains(v)
                || v == 0x2D || v == 0x2E || v == 0x5F
        }
    }

    private static func containsForbiddenHostCharacters(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if v <= 0x20 || v == 0x7F { return true }
            if ";|&$`()<>\\'\"{}*?!~#".unicodeScalars.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func isSafeOptionValue(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func basename(of path: String) -> String {
        if let idx = path.lastIndex(of: "/") {
            return String(path[path.index(after: idx)...])
        }
        return path
    }

    // MARK: - Safe SSH Argv Builder

    /// Builds non-interactive passwordless SSH arguments with muxing and forwarding disabled.
    static func buildSSHArguments(
        spec: SSHRemoteSessionSpec,
        connectTimeoutSeconds: Int = defaultConnectTimeoutSeconds,
        remoteCommand: String = remoteHelperInvocationCommand
    ) -> [String] {
        let clampedTimeout = min(max(connectTimeoutSeconds, 1), 15)
        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "NumberOfPasswordPrompts=0",
            "-o", "ConnectTimeout=\(clampedTimeout)",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "ClearAllForwardings=yes",
            "-o", "ForwardAgent=no",
            "-o", "ForwardX11=no"
        ]
        if let port = spec.port, (1...65_535).contains(port) {
            args.append(contentsOf: ["-p", String(port)])
        }
        if let identityFile = spec.identityFile, isSafeOptionValue(identityFile) {
            args.append(contentsOf: ["-i", identityFile])
        }
        args.append(contentsOf: ["--", spec.destination, remoteCommand])
        return args
    }

    // MARK: - Versioned JSON Codec

    /// Encodes a versioned request payload for the remote macOS helper.
    static func encodeRequest(_ request: CompletionRemoteRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(request)
    }

    /// Decodes and validates a remote helper response, enforcing byte size, protocol version, and item caps.
    static func decodeResponse(
        _ data: Data,
        maxBytes: Int = maxResponseBytes
    ) -> Result<CompletionRemoteResponse, CompletionRemoteProtocolError> {
        guard !data.isEmpty else {
            return .failure(.emptyResponse)
        }
        if data.count > maxBytes {
            return .failure(.oversizedResponse(data.count))
        }

        let decoder = JSONDecoder()
        let decoded: CompletionRemoteResponse
        do {
            decoded = try decoder.decode(CompletionRemoteResponse.self, from: data)
        } catch {
            return .failure(.malformedJSON(error.localizedDescription))
        }

        guard decoded.version == protocolVersion else {
            return .failure(.versionMismatch(expected: protocolVersion, actual: decoded.version))
        }

        if decoded.items.count > maxItemsPerResponse {
            var warnings = decoded.warnings
            warnings.append("Response truncated to \(maxItemsPerResponse) items.")
            let capped = CompletionRemoteResponse(
                version: decoded.version,
                status: decoded.status,
                host: decoded.host,
                cwd: decoded.cwd,
                projectRoot: decoded.projectRoot,
                items: Array(decoded.items.prefix(maxItemsPerResponse)),
                repoFiles: decoded.repoFiles,
                projectConfig: decoded.projectConfig,
                warnings: warnings,
                error: decoded.error)
            return .success(capped)
        }

        return .success(decoded)
    }

    /// Parses `rex_hosts` entries from a raw JSON array of `{ "server": ..., "ssh": ... }` objects.
    static func parseRexHosts(fromRawEntries entries: [[String: String]]) -> [RexHostMapping] {
        entries.compactMap { entry in
            guard let server = entry["server"], let ssh = entry["ssh"] else { return nil }
            return validatedRexHost(server: server, ssh: ssh)
        }
    }

    static func validatedRexHost(server: String, ssh: String) -> RexHostMapping? {
        let server = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let ssh = ssh.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty, !ssh.isEmpty,
            server.rangeOfCharacter(from: .controlCharacters) == nil,
            ssh.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        let tokens = ssh.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard case .accepted = classifySSHSession(args: tokens) else { return nil }
        return RexHostMapping(server: server, ssh: ssh)
    }

    // MARK: - Rex / Claude Code Delivery Classification

    /// Classifies whether inserting an accepted item into Rex / Claude Code should type or paste.
    static func classifyRexDeliveryMode(
        isProviderOutput: Bool,
        rawTemplate: String,
        containsClipboardReference: Bool = false,
        expandedText: String? = nil
    ) -> CompletionRexDeliveryMode {
        if isProviderOutput || containsClipboardReference || templateContainsClipboardToken(rawTemplate) {
            return .paste
        }
        // Bound both the number of simulated events and the time a terminal is busy receiving them.
        let text = expandedText ?? rawTemplate
        guard !text.isEmpty, text.utf16.prefix(1_025).count <= 1_024,
            !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" || $0.value == 127 })
        else { return .paste }
        return .typedText
    }

    /// Checks for `{{clipboard}}` (case-insensitive, allowing whitespace inside braces).
    static func templateContainsClipboardToken(_ rawTemplate: String) -> Bool {
        var searchStart = rawTemplate.startIndex
        while let open = rawTemplate.range(of: "{{", range: searchStart..<rawTemplate.endIndex),
            let close = rawTemplate.range(of: "}}", range: open.upperBound..<rawTemplate.endIndex)
        {
            let token = rawTemplate[open.upperBound..<close.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if token == "clipboard" {
                return true
            }
            searchStart = close.upperBound
        }
        return false
    }

    // MARK: - Validation & Copy Helpers

    /// Rejects executable or local-file URL schemes on remote completion items.
    static func isAllowedRemoteURLScheme(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let parsed = URL(string: trimmed),
            let scheme = parsed.scheme?.lowercased(),
            !scheme.isEmpty
        else { return false }
        return !blockedRemoteURLSchemes.contains(scheme)
    }

    /// User-facing status text shown when a remote host cannot be reached; never falls back to laptop files.
    static func unavailableMessage(for host: String) -> String {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = clean.isEmpty ? "Remote host" : clean
        return "\(label) unavailable — your snippets only"
    }
}
