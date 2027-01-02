import Darwin
import Foundation
#if canImport(SzcastAgentControlCore)
import SzcastAgentControlCore
#endif

public enum AgentControlCLIVersion {
    public static let cliVersion = "1.0.0"
}

public enum AgentControlOutputMode: Sendable, Equatable {
    case json
    case plain
}

public struct AgentControlCLIOutput: Sendable, Equatable {
    public let exitCode: AgentControlExitCode
    public let stdout: String
    public let stderr: String

    public init(exitCode: AgentControlExitCode, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct AgentControlParsedInvocation: Sendable, Equatable {
    public let command: String
    public let args: [String: JSONValue]
    public let dryRun: Bool
    public let fields: [String]?
    public let timeoutMs: Int?
    public let channel: AgentControlChannelSelection
    public let mode: AgentControlOutputMode
    public let readStdin: Bool
    public let showHelp: Bool
    public let rawTail: [String]
}

/// Pure Foundation + Darwin command parser and client for `szcast-cli`.
public enum AgentControlCLI {
    public static let delegatedCommands: Set<String> = [
        "transcribe", "podcast", "models", "history", "export"
    ]

    public static let defaultLimit: Int64 = 25
    public static let maxLimit: Int64 = 100
    public static let minTimeoutMs = 100
    public static let maxTimeoutMs = AgentControlIPC.maxCommandTimeoutSeconds * 1000

    private static let stdinArgByCommand: [String: String] = [
        "notes.create": "body",
        "notes.update": "body",
        "notes.append": "text",
        "snippets.create": "text",
        "snippets.update": "text",
        "clipboard.copy": "text",
        "ai.prompt": "text"
    ]

    private static let positionalKeyByCommand: [String: [String]] = [
        "schema": ["command"],
        "clipboard.search": ["query"],
        "clipboard.get": ["id"],
        "clipboard.pin": ["id"],
        "clipboard.unpin": ["id"],
        "clipboard.clean-url": ["url"],
        "notes.search": ["query"],
        "notes.get": ["id"],
        "notes.append": ["id"],
        "notes.update": ["id"],
        "snippets.search": ["query"],
        "snippets.get": ["id"],
        "snippets.update": ["id"],
        "snippets.delete": ["id"],
        "quicklinks.get": ["id"],
        "quicklinks.delete": ["id"],
        "calc.eval": ["expression"],
        "dict.define": ["term"],
        "files.search": ["query"],
        "dictation.export": ["id"],
        "rooms.switch": ["target"],
        "layouts.apply": ["target"],
        "window.move": ["id", "placement"],
        "system.volume": ["level"],
        "system.mute": ["state"],
        "quicklink.open": ["target"],
        "app.open": ["target"],
        "shortcut.run": ["target"],
        "command.run": ["target"]
    ]

    private static let booleanFlags: Set<String> = [
        "json", "plain", "dry-run", "yes", "stdin", "concealed", "help", "h"
    ]

    private static let valueFlags: Set<String> = [
        "fields", "limit", "timeout", "channel", "kind", "from", "to", "format",
        "title", "body", "text", "name", "keyword", "url", "minutes", "target",
        "placement", "level", "state", "mode", "query", "model", "id", "term",
        "expression", "command"
    ]

    private static let intFlags: Set<String> = ["limit", "timeout", "minutes", "level"]

    public static func execute(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        stdoutIsTTY: Bool = isatty(STDOUT_FILENO) == 1,
        stdinData: (() -> Data)? = nil,
        executablePath: String? = nil,
        sendRequest: ((AgentControlRequest, URL, Int) -> Result<AgentControlResponse, AgentControlIPC.IPCError>)? = nil,
        socketAlive: ((URL) -> Bool)? = nil
    ) -> AgentControlCLIOutput {
        let sender = sendRequest ?? { req, url, timeout in
            AgentControlIPC.send(req, to: url, timeoutSeconds: timeout)
        }
        let aliveProbe = socketAlive ?? { AgentControlIPC.isSocketAlive(at: $0) }

        let fallbackMode = detectFallbackMode(arguments: arguments, stdoutIsTTY: stdoutIsTTY)

        // Check delegated offline CoreML commands before general flag parsing so flags pass through untouched.
        if let first = arguments.first, delegatedCommands.contains(first.lowercased()) {
            return runDelegated(
                subcommand: first.lowercased(),
                tail: Array(arguments.dropFirst()),
                environment: environment,
                executablePath: executablePath,
                mode: fallbackMode
            )
        }

        let invocation: AgentControlParsedInvocation
        do {
            invocation = try parse(arguments: arguments, stdoutIsTTY: stdoutIsTTY)
        } catch let error as AgentControlError {
            return errorOutput(command: "cli", channel: .release, error: error, mode: fallbackMode)
        } catch {
            let err = AgentControlError(
                code: .invalidInput,
                message: String(describing: error),
                suggestedFix: "Run 'szcast-cli --help' or 'szcast-cli schema' to inspect valid flags."
            )
            return errorOutput(command: "cli", channel: .release, error: err, mode: fallbackMode)
        }

        if invocation.showHelp {
            return AgentControlCLIOutput(exitCode: .ok, stdout: usageText() + "\n")
        }

        if invocation.command.isEmpty {
            let err = AgentControlError(
                code: .invalidInput,
                message: "No command specified.",
                suggestedFix: "Run 'szcast-cli status', 'szcast-cli schema', or 'szcast-cli --help'."
            )
            return errorOutput(command: "cli", channel: .release, error: err, mode: invocation.mode)
        }

        // Enforce hard deny-list locally before touching any socket.
        if AgentControlCatalog.isHardDenied(invocation.command) {
            let err = AgentControlError(
                code: .hardDenied,
                message: "'\(invocation.command)' is permanently blocked by the szcast Agent CLI security policy.",
                suggestedFix: "Use the szcast app UI directly; secrets, credentials, shell, and quit cannot be automated."
            )
            return errorOutput(command: invocation.command, channel: .release, error: err, mode: invocation.mode)
        }
        if invocation.command == "command.run",
           let target = invocation.args["target"]?.stringValue,
           AgentControlCatalog.isHardDenied(target) {
            let err = AgentControlError(
                code: .hardDenied,
                message: "'\(target)' is permanently blocked by the szcast Agent CLI security policy.",
                suggestedFix: "Use the szcast app UI directly; secrets, credentials, shell, and quit cannot be automated."
            )
            return errorOutput(command: invocation.command, channel: .release, error: err, mode: invocation.mode)
        }

        // Offline Tier 0 commands work even when szcast.app is closed.
        switch invocation.command {
        case "version":
            return handleVersion(mode: invocation.mode, fields: invocation.fields)
        case "schema":
            return handleSchema(invocation: invocation)
        case "status":
            return handleStatus(
                invocation: invocation,
                environment: environment,
                homeDirectory: homeDirectory,
                sendRequest: sender,
                socketAlive: aliveProbe
            )
        case "doctor":
            return handleDoctor(
                invocation: invocation,
                environment: environment,
                homeDirectory: homeDirectory,
                executablePath: executablePath,
                sendRequest: sender,
                socketAlive: aliveProbe
            )
        default:
            break
        }

        // Validate command against catalog before sending over IPC.
        guard let spec = AgentControlCatalog.command(named: invocation.command) else {
            let err = AgentControlError(
                code: .invalidInput,
                message: "Unknown command '\(invocation.command)'.",
                suggestedFix: "Run 'szcast-cli schema' to list supported commands."
            )
            return errorOutput(command: invocation.command, channel: .release, error: err, mode: invocation.mode)
        }

        var args = invocation.args
        if invocation.readStdin {
            guard spec.supportsStdin, let stdinKey = stdinArgByCommand[spec.id] else {
                let err = AgentControlError(
                    code: .invalidInput,
                    message: "Command '\(spec.id)' does not accept --stdin.",
                    suggestedFix: "Pass arguments via flags; run 'szcast-cli schema \(spec.id)' for details."
                )
                return errorOutput(command: spec.id, channel: .release, error: err, mode: invocation.mode)
            }
            let raw = (stdinData ?? { FileHandle.standardInput.readDataToEndOfFile() })()
            if raw.count > AgentControlIPC.maxRequestBytes {
                let err = AgentControlError(
                    code: .rateLimited,
                    message: "Standard input exceeds \(AgentControlIPC.maxRequestBytes) bytes.",
                    suggestedFix: "Shorten input below \(AgentControlIPC.maxRequestBytes) bytes and retry."
                )
                return errorOutput(command: spec.id, channel: .release, error: err, mode: invocation.mode)
            }
            guard let text = String(data: raw, encoding: .utf8) else {
                let err = AgentControlError(
                    code: .invalidInput,
                    message: "Standard input must be valid UTF-8.",
                    suggestedFix: "Encode input as UTF-8 and retry."
                )
                return errorOutput(command: spec.id, channel: .release, error: err, mode: invocation.mode)
            }
            args[stdinKey] = .string(text)
        }

        if spec.requiresYes && !invocation.dryRun && args["yes"]?.boolValue != true {
            let err = AgentControlError(
                code: .missingConfirmation,
                message: "'\(spec.id)' requires explicit confirmation with --yes.",
                suggestedFix: "Re-run with --yes to execute, or pass --dry-run to preview."
            )
            return errorOutput(command: spec.id, channel: .release, error: err, mode: invocation.mode)
        }

        // Resolve socket candidates and fail fast on invalid config paths.
        let candidates: [AgentControlSocketCandidate]
        do {
            candidates = try AgentControlPaths.resolvedCandidates(
                requested: invocation.channel,
                environment: environment,
                homeDirectory: homeDirectory
            )
        } catch let pathError as AgentControlPaths.PathError {
            return pathErrorOutput(command: spec.id, error: pathError, mode: invocation.mode)
        } catch {
            let err = AgentControlError(
                code: .invalidPath,
                message: String(describing: error),
                suggestedFix: "Check SZCAST_CONFIG_DIR and retry."
            )
            return errorOutput(command: spec.id, channel: .release, error: err, mode: invocation.mode)
        }

        let clientTag = environment["SZCAST_CLIENT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let request = AgentControlRequest(
            command: spec.id,
            args: args,
            dryRun: invocation.dryRun,
            fields: invocation.fields,
            client: (clientTag?.isEmpty == false) ? clientTag : nil,
            timeoutMs: invocation.timeoutMs
        )
        let timeoutSeconds = invocation.timeoutMs.map { max(1, ($0 + 999) / 1000) }
            ?? AgentControlIPC.defaultCommandTimeoutSeconds

        guard let target = selectLiveCandidate(candidates: candidates, aliveProbe: aliveProbe) else {
            let fallbackChannel = candidates.first?.channel ?? .release
            let paths = candidates.map(\.url.path).joined(separator: ", ")
            let err = AgentControlError(
                code: .appUnreachable,
                message: "No running szcast Agent Control socket found (\(paths)).",
                suggestedFix: "Launch szcast and enable 'Agent CLI' under szcast Settings -> Agent CLI."
            )
            return errorOutput(command: spec.id, channel: fallbackChannel, error: err, mode: invocation.mode)
        }

        return dispatch(
            request: request,
            candidate: target,
            timeoutSeconds: timeoutSeconds,
            fields: invocation.fields,
            mode: invocation.mode,
            sendRequest: sender
        )
    }

    public static func parse(arguments: [String], stdoutIsTTY: Bool) throws -> AgentControlParsedInvocation {
        var modeOverride: AgentControlOutputMode?
        var dryRun = false
        var readStdin = false
        var showHelp = false
        var fields: [String]?
        var timeoutMs: Int?
        var channel: AgentControlChannelSelection = .auto
        var args: [String: JSONValue] = [:]
        var positionals: [String] = []
        var stopOptions = false

        var idx = 0
        while idx < arguments.count {
            let token = arguments[idx]
            if stopOptions {
                positionals.append(token)
                idx += 1
                continue
            }
            if token == "--" {
                stopOptions = true
                idx += 1
                continue
            }
            if token == "-h" || token == "--help" {
                showHelp = true
                idx += 1
                continue
            }
            if token.hasPrefix("--") {
                let rawFlag = String(token.dropFirst(2))
                let parts = rawFlag.split(separator: "=", maxSplits: 1).map(String.init)
                let name = parts[0]
                let inlineValue = parts.count > 1 ? parts[1] : nil

                if booleanFlags.contains(name) {
                    guard inlineValue == nil else {
                        throw invalidInput("Flag '--\(name)' does not accept a value.")
                    }
                    switch name {
                    case "json": modeOverride = .json
                    case "plain": modeOverride = .plain
                    case "dry-run": dryRun = true
                    case "stdin": readStdin = true
                    case "yes": args["yes"] = .bool(true)
                    case "concealed": args["concealed"] = .bool(true)
                    case "help", "h": showHelp = true
                    default: break
                    }
                    idx += 1
                    continue
                }

                guard valueFlags.contains(name) else {
                    throw invalidInput("Unknown flag '--\(name)'.")
                }
                let value: String
                if let inlineValue {
                    value = inlineValue
                } else {
                    guard idx + 1 < arguments.count else {
                        throw invalidInput("Flag '--\(name)' requires a value.")
                    }
                    idx += 1
                    value = arguments[idx]
                }

                switch name {
                case "fields":
                    let parsed = value.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    guard !parsed.isEmpty else {
                        throw invalidInput("Flag '--fields' must list at least one field name.")
                    }
                    fields = parsed
                case "channel":
                    guard let sel = AgentControlChannelSelection(rawValue: value.lowercased()) else {
                        throw invalidInput("Invalid '--channel' value '\(value)'. Expected auto, release, or dev.")
                    }
                    channel = sel
                case "limit":
                    guard let parsed = Int64(value), (1...maxLimit).contains(parsed) else {
                        throw invalidInput("Flag '--limit' must be an integer between 1 and \(maxLimit).")
                    }
                    args["limit"] = .int(parsed)
                case "timeout":
                    guard let parsed = Int(value), (minTimeoutMs...maxTimeoutMs).contains(parsed) else {
                        throw invalidInput(
                            "Flag '--timeout' must be between \(minTimeoutMs) and \(maxTimeoutMs) ms."
                        )
                    }
                    timeoutMs = parsed
                default:
                    if intFlags.contains(name) {
                        guard let parsed = Int64(value) else {
                            throw invalidInput("Flag '--\(name)' must be an integer.")
                        }
                        args[name] = .int(parsed)
                    } else {
                        args[name] = .string(value)
                    }
                }
                idx += 1
                continue
            }

            positionals.append(token)
            idx += 1
        }

        let mode = modeOverride ?? (stdoutIsTTY ? .plain : .json)
        if showHelp || positionals.isEmpty {
            return AgentControlParsedInvocation(
                command: "",
                args: args,
                dryRun: dryRun,
                fields: fields,
                timeoutMs: timeoutMs,
                channel: channel,
                mode: mode,
                readStdin: readStdin,
                showHelp: showHelp,
                rawTail: positionals
            )
        }

        // Resolve noun-verb command (e.g. `notes list` or `notes.list`).
        let first = positionals[0].lowercased()
        let command: String
        let rest: [String]
        if first.contains(".") || ["status", "doctor", "schema", "version"].contains(first) {
            command = AgentControlCatalog.normalizeCommandID(first)
            rest = Array(positionals.dropFirst())
        } else if positionals.count >= 2 {
            command = "\(first).\(positionals[1].lowercased())"
            rest = Array(positionals.dropFirst(2))
        } else {
            command = first
            rest = []
        }

        if let keys = positionalKeyByCommand[command] {
            for (posIdx, key) in keys.enumerated() where posIdx < rest.count && args[key] == nil {
                if intFlags.contains(key) {
                    guard let parsed = Int64(rest[posIdx]) else {
                        throw invalidInput("Argument '\(key)' must be an integer.")
                    }
                    args[key] = .int(parsed)
                } else {
                    args[key] = .string(rest[posIdx])
                }
            }
            if rest.count > keys.count {
                throw invalidInput("Unexpected extra argument '\(rest[keys.count])' for '\(command)'.")
            }
        } else if let extra = rest.first {
            throw invalidInput("Unexpected positional argument '\(extra)' for '\(command)'.")
        }

        return AgentControlParsedInvocation(
            command: command,
            args: args,
            dryRun: dryRun,
            fields: fields,
            timeoutMs: timeoutMs,
            channel: channel,
            mode: mode,
            readStdin: readStdin,
            showHelp: false,
            rawTail: rest
        )
    }

    // MARK: - Tier 0 Offline Commands

    private static func handleVersion(mode: AgentControlOutputMode, fields: [String]?) -> AgentControlCLIOutput {
        let data: JSONValue = .object([
            "cliVersion": .string(AgentControlCLIVersion.cliVersion),
            "protocolVersion": .int(Int64(AgentControlProtocol.version))
        ])
        let resp = AgentControlResponse.success(
            id: UUID().uuidString,
            channel: .release,
            command: "version",
            data: applyProjection(data, fields: fields)
        )
        return successOutput(resp, mode: mode)
    }

    private static func handleSchema(invocation: AgentControlParsedInvocation) -> AgentControlCLIOutput {
        let target = invocation.args["command"]?.stringValue
        if let target, AgentControlCatalog.isHardDenied(target) {
            let err = AgentControlError(
                code: .hardDenied,
                message: "'\(target)' is permanently blocked by the szcast Agent CLI security policy.",
                suggestedFix: "Run 'szcast-cli schema' to inspect allowed commands."
            )
            return errorOutput(command: "schema", channel: .release, error: err, mode: invocation.mode)
        }
        let schema = AgentControlCatalog.schemaJSON(for: target)
        if let target, schema.objectValue?["found"]?.boolValue == false {
            let err = AgentControlError(
                code: .notFound,
                message: "Unknown command '\(target)' in schema.",
                suggestedFix: "Run 'szcast-cli schema' to list supported commands."
            )
            return errorOutput(command: "schema", channel: .release, error: err, mode: invocation.mode)
        }
        let resp = AgentControlResponse.success(
            id: UUID().uuidString,
            channel: .release,
            command: "schema",
            data: applyProjection(schema, fields: invocation.fields)
        )
        return successOutput(resp, mode: invocation.mode)
    }

    private static func handleStatus(
        invocation: AgentControlParsedInvocation,
        environment: [String: String],
        homeDirectory: URL,
        sendRequest: (AgentControlRequest, URL, Int) -> Result<AgentControlResponse, AgentControlIPC.IPCError>,
        socketAlive: (URL) -> Bool
    ) -> AgentControlCLIOutput {
        let candidates: [AgentControlSocketCandidate]
        do {
            candidates = try AgentControlPaths.resolvedCandidates(
                requested: invocation.channel,
                environment: environment,
                homeDirectory: homeDirectory
            )
        } catch let pathError as AgentControlPaths.PathError {
            return pathErrorOutput(command: "status", error: pathError, mode: invocation.mode)
        } catch {
            let err = AgentControlError(
                code: .invalidPath,
                message: String(describing: error),
                suggestedFix: "Check SZCAST_CONFIG_DIR."
            )
            return errorOutput(command: "status", channel: .release, error: err, mode: invocation.mode)
        }

        if let target = selectLiveCandidate(candidates: candidates, aliveProbe: socketAlive) {
            let req = AgentControlRequest(
                command: "status",
                fields: invocation.fields,
                client: environment["SZCAST_CLIENT"],
                timeoutMs: invocation.timeoutMs
            )
            let timeout = invocation.timeoutMs.map { max(1, ($0 + 999) / 1000) } ?? 5
            return dispatch(
                request: req,
                candidate: target,
                timeoutSeconds: timeout,
                fields: invocation.fields,
                mode: invocation.mode,
                sendRequest: sendRequest
            )
        }

        let primary = candidates.first
        let data: JSONValue = .object([
            "running": .bool(false),
            "channel": .string((primary?.channel ?? .release).rawValue),
            "cliVersion": .string(AgentControlCLIVersion.cliVersion),
            "protocolVersion": .int(Int64(AgentControlProtocol.version)),
            "socketPath": primary.map { .string($0.url.path) } ?? .null
        ])
        let resp = AgentControlResponse.success(
            id: UUID().uuidString,
            channel: primary?.channel ?? .release,
            command: "status",
            data: applyProjection(data, fields: invocation.fields)
        )
        return successOutput(resp, mode: invocation.mode)
    }

    private static func handleDoctor(
        invocation: AgentControlParsedInvocation,
        environment: [String: String],
        homeDirectory: URL,
        executablePath: String?,
        sendRequest: (AgentControlRequest, URL, Int) -> Result<AgentControlResponse, AgentControlIPC.IPCError>,
        socketAlive: (URL) -> Bool
    ) -> AgentControlCLIOutput {
        let candidates: [AgentControlSocketCandidate]
        do {
            candidates = try AgentControlPaths.resolvedCandidates(
                requested: invocation.channel,
                environment: environment,
                homeDirectory: homeDirectory
            )
        } catch let pathError as AgentControlPaths.PathError {
            return pathErrorOutput(command: "doctor", error: pathError, mode: invocation.mode)
        } catch {
            let err = AgentControlError(
                code: .invalidPath,
                message: String(describing: error),
                suggestedFix: "Use a shorter SZCAST_CONFIG_DIR."
            )
            return errorOutput(command: "doctor", channel: .release, error: err, mode: invocation.mode)
        }

        let live = selectLiveCandidate(candidates: candidates, aliveProbe: socketAlive)
        let target = live ?? candidates.first
        var checks: [JSONValue] = []
        var protocolMismatch = false

        if let target {
            let byteCount = target.url.path.utf8.count
            checks.append(.object([
                "name": .string("socketPathLength"),
                "ok": .bool(byteCount <= AgentControlPaths.maxSocketPathBytes),
                "bytes": .int(Int64(byteCount)),
                "limit": .int(Int64(AgentControlPaths.maxSocketPathBytes))
            ]))
            let dirMode = posixMode(of: target.url.deletingLastPathComponent().path)
            let sockMode = posixMode(of: target.url.path)
            checks.append(.object([
                "name": .string("socketDirectoryPermissions"),
                "ok": .bool(dirMode == 0o700),
                "mode": dirMode.map { .string(String(format: "%04o", $0)) } ?? .null
            ]))
            checks.append(.object([
                "name": .string("socketPermissions"),
                "ok": .bool(sockMode == 0o600),
                "mode": sockMode.map { .string(String(format: "%04o", $0)) } ?? .null
            ]))
        }

        if let live {
            let res = sendRequest(AgentControlRequest(command: "status", client: environment["SZCAST_CLIENT"]),
                                  live.url, 5)
            switch res {
            case .success(let resp):
                let match = resp.version == AgentControlProtocol.version
                if !match { protocolMismatch = true }
                checks.append(.object([
                    "name": .string("protocolVersion"),
                    "ok": .bool(match),
                    "cliVersion": .int(Int64(AgentControlProtocol.version)),
                    "appVersion": .int(Int64(resp.version))
                ]))
            case .failure(let err):
                checks.append(.object([
                    "name": .string("protocolVersion"),
                    "ok": .bool(false),
                    "detail": .string(String(describing: err))
                ]))
            }
        } else {
            checks.append(.object([
                "name": .string("appSocket"),
                "ok": .bool(false),
                "detail": .string("No live szcast socket detected")
            ]))
        }

        let transcribePath = findTranscribeExecutable(environment: environment, executablePath: executablePath)
        checks.append(.object([
            "name": .string("szcastTranscribe"),
            "ok": .bool(transcribePath != nil),
            "path": transcribePath.map(JSONValue.string) ?? .null
        ]))

        let symlinkURL = homeDirectory.appendingPathComponent(".local/bin/szcast-cli")
        let symlinkExists = FileManager.default.fileExists(atPath: symlinkURL.path)
        checks.append(.object([
            "name": .string("cliSymlink"),
            "ok": .bool(symlinkExists),
            "path": .string(symlinkURL.path)
        ]))

        if protocolMismatch {
            let err = AgentControlError(
                code: .protocolMismatch,
                message: "CLI and szcast.app wire protocol versions do not match.",
                suggestedFix: "Update ~/.local/bin/szcast-cli from the installed szcast.app bundle."
            )
            return errorOutput(command: "doctor", channel: live?.channel ?? .release,
                               error: err, mode: invocation.mode)
        }

        let data: JSONValue = .object([
            "cliVersion": .string(AgentControlCLIVersion.cliVersion),
            "protocolVersion": .int(Int64(AgentControlProtocol.version)),
            "channel": .string((target?.channel ?? .release).rawValue),
            "checks": .array(checks)
        ])
        let resp = AgentControlResponse.success(
            id: UUID().uuidString,
            channel: target?.channel ?? .release,
            command: "doctor",
            data: applyProjection(data, fields: invocation.fields)
        )
        return successOutput(resp, mode: invocation.mode)
    }

    // MARK: - Delegation to Unbundled `szcast-transcribe`

    public static func findTranscribeExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        executablePath: String? = nil
    ) -> String? {
        let fm = FileManager.default
        if let override = environment["SZCAST_TRANSCRIBE_BIN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty, fm.isExecutableFile(atPath: override) {
            return override
        }
        if let executablePath, !executablePath.isEmpty {
            let sibling = URL(fileURLWithPath: executablePath)
                .deletingLastPathComponent()
                .appendingPathComponent("szcast-transcribe")
                .path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        var searchDirs: [String] = []
        if let pathEnv = environment["PATH"] {
            searchDirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        searchDirs.append(contentsOf: ["/opt/homebrew/bin", "/usr/local/bin"])
        for dir in searchDirs where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent("szcast-transcribe").path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func runDelegated(
        subcommand: String,
        tail: [String],
        environment: [String: String],
        executablePath: String?,
        mode: AgentControlOutputMode
    ) -> AgentControlCLIOutput {
        guard let binary = findTranscribeExecutable(environment: environment, executablePath: executablePath) else {
            let err = AgentControlError(
                code: .notFound,
                message: "Offline transcription tool 'szcast-transcribe' is not installed.",
                suggestedFix: "Build the separate szcast-transcribe target and place it on PATH, "
                    + "or set SZCAST_TRANSCRIBE_BIN."
            )
            return errorOutput(command: subcommand, channel: .release, error: err, mode: mode)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = [subcommand] + tail
        proc.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let code = AgentControlExitCode(rawValue: proc.terminationStatus)
                ?? (proc.terminationStatus == 0 ? .ok : .internalError)
            return AgentControlCLIOutput(
                exitCode: code,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            let err = AgentControlError(
                code: .internalError,
                message: "Failed to launch szcast-transcribe: \(error.localizedDescription)",
                suggestedFix: "Verify permissions on '\(binary)' and retry."
            )
            return errorOutput(command: subcommand, channel: .release, error: err, mode: mode)
        }
    }

    // MARK: - Transport & Formatting

    private static func dispatch(
        request: AgentControlRequest,
        candidate: AgentControlSocketCandidate,
        timeoutSeconds: Int,
        fields: [String]?,
        mode: AgentControlOutputMode,
        sendRequest: (AgentControlRequest, URL, Int) -> Result<AgentControlResponse, AgentControlIPC.IPCError>
    ) -> AgentControlCLIOutput {
        switch sendRequest(request, candidate.url, timeoutSeconds) {
        case .success(let response):
            if response.version != AgentControlProtocol.version {
                let err = AgentControlError(
                    code: .protocolMismatch,
                    message: "CLI wire version \(AgentControlProtocol.version) != app version \(response.version).",
                    suggestedFix: "Run 'szcast-cli doctor' and update ~/.local/bin/szcast-cli."
                )
                return errorOutput(command: request.command, channel: response.channel, error: err, mode: mode)
            }
            if response.ok {
                let projected = AgentControlResponse.success(
                    id: response.id,
                    channel: response.channel,
                    command: response.command,
                    dryRun: response.dryRun,
                    truncated: response.truncated,
                    data: response.data.map { applyProjection($0, fields: fields) }
                )
                return successOutput(projected, mode: mode)
            }
            let err = response.error ?? AgentControlError(
                code: .internalError,
                message: "Command '\(request.command)' failed without an error payload.",
                suggestedFix: "Inspect szcast logs or retry."
            )
            return errorOutput(command: response.command, channel: response.channel, error: err, mode: mode)
        case .failure(let ipcError):
            let mapped = mapIPCError(ipcError, socketPath: candidate.url.path)
            return errorOutput(command: request.command, channel: candidate.channel, error: mapped, mode: mode)
        }
    }

    private static func mapIPCError(_ error: AgentControlIPC.IPCError, socketPath: String) -> AgentControlError {
        switch error {
        case .pathTooLong(_, let byteCount, let limit):
            return AgentControlError(
                code: .invalidPath,
                message: "Socket path is \(byteCount) bytes (max \(limit)).",
                suggestedFix: "Set SZCAST_CONFIG_DIR to a shorter directory path."
            )
        case .payloadTooLarge(let bytes, let limit):
            return AgentControlError(
                code: .rateLimited,
                message: "IPC payload is \(bytes) bytes (limit \(limit)).",
                suggestedFix: "Lower --limit or project fewer columns with --fields."
            )
        case .peerCheckFailed:
            return AgentControlError(
                code: .hardDenied,
                message: "Refused socket owned by another user at '\(socketPath)'.",
                suggestedFix: "Ensure szcast runs under your own macOS user account."
            )
        case .readFailed, .writeFailed:
            return AgentControlError(
                code: .timeout,
                message: "Connection interrupted or timed out talking to '\(socketPath)'.",
                suggestedFix: "Increase --timeout or check 'szcast-cli status'."
            )
        default:
            return AgentControlError(
                code: .appUnreachable,
                message: "Could not communicate with szcast at '\(socketPath)' (\(error)).",
                suggestedFix: "Ensure szcast is running with Settings -> Agent CLI enabled."
            )
        }
    }

    private static func pathErrorOutput(
        command: String,
        error: AgentControlPaths.PathError,
        mode: AgentControlOutputMode
    ) -> AgentControlCLIOutput {
        let mapped: AgentControlError
        switch error {
        case .emptyConfigDirectory:
            mapped = AgentControlError(
                code: .invalidPath,
                message: "SZCAST_CONFIG_DIR is empty.",
                suggestedFix: "Unset SZCAST_CONFIG_DIR or point it to a valid directory."
            )
        case .socketPathTooLong(let path, let byteCount, let limit):
            mapped = AgentControlError(
                code: .invalidPath,
                message: "Socket path '\(path)' is \(byteCount) UTF-8 bytes (limit \(limit)).",
                suggestedFix: "Set SZCAST_CONFIG_DIR to a shorter directory path."
            )
        }
        return errorOutput(command: command, channel: .release, error: mapped, mode: mode)
    }

    private static func selectLiveCandidate(
        candidates: [AgentControlSocketCandidate],
        aliveProbe: (URL) -> Bool
    ) -> AgentControlSocketCandidate? {
        candidates.first(where: { aliveProbe($0.url) })
    }

    private static func applyProjection(_ value: JSONValue, fields: [String]?) -> JSONValue {
        guard let fields, !fields.isEmpty else { return value }
        return value.projecting(fields: fields)
    }

    private static func successOutput(
        _ response: AgentControlResponse,
        mode: AgentControlOutputMode
    ) -> AgentControlCLIOutput {
        switch mode {
        case .json:
            return AgentControlCLIOutput(exitCode: .ok, stdout: encodeJSON(response) + "\n")
        case .plain:
            return AgentControlCLIOutput(exitCode: .ok, stdout: formatPlain(response) + "\n")
        }
    }

    private static func errorOutput(
        command: String,
        channel: AgentControlChannel,
        error: AgentControlError,
        mode: AgentControlOutputMode
    ) -> AgentControlCLIOutput {
        let response = AgentControlResponse.failure(
            id: UUID().uuidString,
            channel: channel,
            command: command,
            error: error
        )
        switch mode {
        case .json:
            return AgentControlCLIOutput(exitCode: error.exitCode, stdout: "", stderr: encodeJSON(response) + "\n")
        case .plain:
            let text = "error (\(error.code.rawValue)): \(error.message)\nfix: \(error.suggestedFix)\n"
            return AgentControlCLIOutput(exitCode: error.exitCode, stdout: "", stderr: text)
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return #"{"ok":false,"error":{"code":"INTERNAL_ERROR","message":"JSON encoding failed"}}"#
        }
        return string
    }

    private static func formatPlain(_ response: AgentControlResponse) -> String {
        guard let data = response.data else {
            return "\(response.command): ok (\(response.channel.rawValue))"
        }
        return renderPlain(data, indent: 0)
    }

    private static func renderPlain(_ value: JSONValue, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        switch value {
        case .null:
            return "null"
        case .bool(let b):
            return b ? "true" : "false"
        case .int(let i):
            return String(i)
        case .double(let d):
            return String(d)
        case .string(let s):
            return s
        case .array(let items):
            if items.isEmpty { return "(empty)" }
            return items.map { "\(pad)- \(renderPlain($0, indent: indent + 1))" }.joined(separator: "\n")
        case .object(let dict):
            return dict.keys.sorted().compactMap { key -> String? in
                guard let v = dict[key] else { return nil }
                switch v {
                case .array, .object:
                    return "\(pad)\(key):\n\(renderPlain(v, indent: indent + 1))"
                default:
                    return "\(pad)\(key): \(renderPlain(v, indent: 0))"
                }
            }.joined(separator: "\n")
        }
    }

    private static func posixMode(of path: String) -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Int(info.st_mode & 0o777)
    }

    private static func detectFallbackMode(arguments: [String], stdoutIsTTY: Bool) -> AgentControlOutputMode {
        var override: AgentControlOutputMode?
        for arg in arguments {
            if arg == "--" { break }
            if arg == "--json" { override = .json }
            if arg == "--plain" { override = .plain }
        }
        return override ?? (stdoutIsTTY ? .plain : .json)
    }

    private static func invalidInput(_ message: String) -> AgentControlError {
        AgentControlError(
            code: .invalidInput,
            message: message,
            suggestedFix: "Run 'szcast-cli schema' or 'szcast-cli --help' for valid syntax."
        )
    }

    public static func usageText() -> String {
        """
        szcast-cli \(AgentControlCLIVersion.cliVersion) (protocol v\(AgentControlProtocol.version))

        Usage:
          szcast-cli <domain> <verb> [args] [flags]
          szcast-cli status | doctor | schema [domain.verb] | version
          szcast-cli transcribe | podcast | models | history | export [...]  (via szcast-transcribe)

        Global flags:
          --json | --plain         Force JSON or plain text (auto-JSON when piped)
          --fields a,b,c           Project output object/array keys
          --limit <1-100>          Limit list/search results
          --dry-run                Preview mutating commands without executing
          --yes                    Confirm destructive commands
          --stdin                  Read UTF-8 body/text from stdin
          --timeout <ms>           Timeout in milliseconds (100-300000)
          --channel auto|release|dev
        """
    }
}
