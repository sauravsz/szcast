import Foundation

public enum AgentControlTier: String, Codable, Sendable, CaseIterable {
    case discovery
    case read
    case write
    case ui
    case ai
}

public struct AgentControlFlagSpec: Codable, Sendable, Equatable {
    public let name: String
    public let type: String
    public let required: Bool
    public let description: String
    public let defaultValue: String?

    public init(
        name: String,
        type: String,
        required: Bool = false,
        description: String,
        defaultValue: String? = nil
    ) {
        self.name = name
        self.type = type
        self.required = required
        self.description = description
        self.defaultValue = defaultValue
    }
}

public struct AgentControlCommandSpec: Codable, Sendable, Equatable {
    public let id: String
    public let domain: String
    public let verb: String
    public let tier: AgentControlTier
    public let summary: String
    public let requiresYes: Bool
    public let supportsDryRun: Bool
    public let supportsStdin: Bool
    public let featureGate: String?
    public let flags: [AgentControlFlagSpec]
    public let examples: [String]

    public init(
        id: String,
        tier: AgentControlTier,
        summary: String,
        requiresYes: Bool = false,
        supportsDryRun: Bool = false,
        supportsStdin: Bool = false,
        featureGate: String? = nil,
        flags: [AgentControlFlagSpec] = [],
        examples: [String] = []
    ) {
        let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
        self.id = id
        self.domain = parts.first ?? id
        self.verb = parts.count > 1 ? parts[1] : ""
        self.tier = tier
        self.summary = summary
        self.requiresYes = requiresYes
        self.supportsDryRun = supportsDryRun
        self.supportsStdin = supportsStdin
        self.featureGate = featureGate
        self.flags = flags
        self.examples = examples
    }
}

/// Declarative manifest and immutable hard deny-list for `szcast-cli`.
public enum AgentControlCatalog {
    /// Tokens that are permanently denied regardless of Settings toggles.
    public static let hardDeniedTokens: Set<String> = [
        "keesz",
        "totp",
        "hotp",
        "steam",
        "bitwarden",
        "autofill",
        "duckduckgo",
        "generateduckaddress",
        "keychain",
        "sealedsecret",
        "sealedsecretvault",
        "secrets",
        "secret",
        "password",
        "passwords",
        "credential",
        "credentials",
        "2fa",
        "recovery",
        "runshellcommand",
        "shell",
        "jseval",
        "quit"
    ]

    /// Substrings checked on compact normalized identifiers for compound names.
    public static let hardDeniedSubstrings: [String] = [
        "keesz",
        "bitwarden",
        "autofill",
        "duckduckgo",
        "generateduckaddress",
        "sealedsecret",
        "runshellcommand",
        "jseval",
        "keychain"
    ]

    public static func normalizeCommandID(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: ".")
    }

    /// Returns `true` if a command, domain, or identifier touches any hard-denied surface.
    public static func isHardDenied(_ identifier: String) -> Bool {
        let lowered = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return false }

        let compact = lowered
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
        if hardDeniedSubstrings.contains(where: { compact.contains($0) }) {
            return true
        }

        let segments = lowered.split { ch in
            ch == "." || ch == "-" || ch == "_" || ch == " " || ch == "/" || ch == ":"
        }.map(String.init)
        return segments.contains(where: { hardDeniedTokens.contains($0) })
    }

    private static let limitFlag = AgentControlFlagSpec(
        name: "limit", type: "int", description: "Max items to return (1-100)", defaultValue: "25"
    )
    private static let idFlag = AgentControlFlagSpec(
        name: "id", type: "string", required: true, description: "Item identifier"
    )
    private static let queryFlag = AgentControlFlagSpec(
        name: "query", type: "string", required: true, description: "Search query"
    )

    public static let commands: [AgentControlCommandSpec] = [
        // Tier 0 — Discovery & Diagnostics
        AgentControlCommandSpec(
            id: "status", tier: .discovery,
            summary: "Report app running state, channel, protocol version, enabled tiers, and socket path",
            examples: ["szcast-cli status --json"]
        ),
        AgentControlCommandSpec(
            id: "doctor", tier: .discovery,
            summary: "Check CLI symlink, socket permissions, path length, version match, and szcast-transcribe",
            examples: ["szcast-cli doctor --json"]
        ),
        AgentControlCommandSpec(
            id: "schema", tier: .discovery,
            summary: "Emit machine-readable command catalog, tiers, flags, and examples",
            flags: [AgentControlFlagSpec(name: "command", type: "string", description: "Optional domain.verb")],
            examples: ["szcast-cli schema", "szcast-cli schema notes.create"]
        ),
        AgentControlCommandSpec(
            id: "version", tier: .discovery,
            summary: "Print CLI version and wire protocol version",
            examples: ["szcast-cli version --json"]
        ),

        // Tier 1 — Read-Only
        AgentControlCommandSpec(
            id: "clipboard.list", tier: .read,
            summary: "List recent clipboard entries (concealed and transient entries excluded)",
            flags: [limitFlag, AgentControlFlagSpec(name: "kind", type: "string", description: "text|image|file")],
            examples: ["szcast-cli clipboard list --limit 10 --json"]
        ),
        AgentControlCommandSpec(
            id: "clipboard.search", tier: .read,
            summary: "Search clipboard history (concealed and transient entries excluded)",
            flags: [queryFlag, limitFlag]
        ),
        AgentControlCommandSpec(
            id: "clipboard.get", tier: .read,
            summary: "Fetch one non-concealed clipboard entry by ID",
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "notes.list", tier: .read,
            summary: "List saved notes metadata",
            flags: [limitFlag]
        ),
        AgentControlCommandSpec(
            id: "notes.search", tier: .read,
            summary: "Search notes",
            flags: [queryFlag, limitFlag]
        ),
        AgentControlCommandSpec(
            id: "notes.get", tier: .read,
            summary: "Read a single note by ID",
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "snippets.list", tier: .read,
            summary: "List saved snippets",
            flags: [limitFlag]
        ),
        AgentControlCommandSpec(
            id: "snippets.search", tier: .read,
            summary: "Search snippets",
            flags: [queryFlag, limitFlag]
        ),
        AgentControlCommandSpec(
            id: "snippets.get", tier: .read,
            summary: "Fetch a snippet by ID",
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "quicklinks.list", tier: .read,
            summary: "List saved quicklinks",
            flags: [limitFlag]
        ),
        AgentControlCommandSpec(
            id: "quicklinks.get", tier: .read,
            summary: "Fetch a quicklink by ID",
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "calc.eval", tier: .read,
            summary: "Evaluate an expression via CalcEngine",
            flags: [AgentControlFlagSpec(name: "expression", type: "string", required: true, description: "Math/unit")],
            examples: ["szcast-cli calc eval \"120 USD in INR\" --json"]
        ),
        AgentControlCommandSpec(
            id: "dict.define", tier: .read,
            summary: "Look up a dictionary term headlessly",
            flags: [AgentControlFlagSpec(name: "term", type: "string", required: true, description: "Word or phrase")]
        ),
        AgentControlCommandSpec(
            id: "files.search", tier: .read,
            summary: "Search indexed files respecting ignore rules",
            flags: [queryFlag, limitFlag]
        ),
        AgentControlCommandSpec(
            id: "calendar.list", tier: .read,
            summary: "List upcoming calendar events and reminders",
            featureGate: "calendar",
            flags: [
                AgentControlFlagSpec(name: "from", type: "string", description: "ISO-8601 start timestamp"),
                AgentControlFlagSpec(name: "to", type: "string", description: "ISO-8601 end timestamp"),
                limitFlag
            ]
        ),
        AgentControlCommandSpec(
            id: "windows.list", tier: .read,
            summary: "List active windows with app, bundle ID, title, bounds, and ID"
        ),
        AgentControlCommandSpec(
            id: "rooms.list", tier: .read,
            summary: "List saved rooms"
        ),
        AgentControlCommandSpec(
            id: "layouts.list", tier: .read,
            summary: "List saved window layouts"
        ),
        AgentControlCommandSpec(
            id: "focus.status", tier: .read,
            summary: "Report Focus Timer phase, remaining seconds, and state"
        ),
        AgentControlCommandSpec(
            id: "commands.list", tier: .read,
            summary: "List allowlisted command IDs and custom commands (hard-denied excluded)"
        ),
        AgentControlCommandSpec(
            id: "dictation.models", tier: .read,
            summary: "List available dictation models"
        ),
        AgentControlCommandSpec(
            id: "dictation.history", tier: .read,
            summary: "List recent dictation transcripts",
            flags: [limitFlag]
        ),
        AgentControlCommandSpec(
            id: "dictation.export", tier: .read,
            summary: "Export a stored transcript by ID",
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "format", type: "string", description: "txt|md|srt|vtt|json",
                                     defaultValue: "md")
            ]
        ),
        AgentControlCommandSpec(
            id: "stats.summary", tier: .read,
            summary: "Return aggregate non-sensitive usage counts"
        ),

        // Tier 2 — Safe Headless Mutations
        AgentControlCommandSpec(
            id: "notes.create", tier: .write,
            summary: "Create a note headlessly",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                AgentControlFlagSpec(name: "title", type: "string", required: true, description: "Note title"),
                AgentControlFlagSpec(name: "body", type: "string", description: "Note Markdown body")
            ],
            examples: ["szcast-cli notes create --title Standup --body \"Shipped Phase 1\" --dry-run"]
        ),
        AgentControlCommandSpec(
            id: "notes.append", tier: .write,
            summary: "Append text to an existing note",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "text", type: "string", description: "Text to append")
            ]
        ),
        AgentControlCommandSpec(
            id: "notes.update", tier: .write,
            summary: "Update a note with optimistic conflict checks",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "title", type: "string", description: "Updated title"),
                AgentControlFlagSpec(name: "body", type: "string", description: "Updated body")
            ]
        ),
        AgentControlCommandSpec(
            id: "snippets.create", tier: .write,
            summary: "Create a snippet with unique keyword check",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                AgentControlFlagSpec(name: "name", type: "string", required: true, description: "Snippet name"),
                AgentControlFlagSpec(name: "text", type: "string", description: "Snippet expansion text"),
                AgentControlFlagSpec(name: "keyword", type: "string", description: "Optional trigger keyword")
            ]
        ),
        AgentControlCommandSpec(
            id: "snippets.update", tier: .write,
            summary: "Update an existing snippet",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "name", type: "string", description: "Updated name"),
                AgentControlFlagSpec(name: "text", type: "string", description: "Updated expansion text"),
                AgentControlFlagSpec(name: "keyword", type: "string", description: "Updated trigger keyword")
            ]
        ),
        AgentControlCommandSpec(
            id: "snippets.delete", tier: .write,
            summary: "Delete a snippet by ID (requires --yes)",
            requiresYes: true, supportsDryRun: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "yes", type: "bool", required: true, description: "Confirm deletion")
            ]
        ),
        AgentControlCommandSpec(
            id: "quicklinks.create", tier: .write,
            summary: "Create a quicklink with URL scheme validation",
            supportsDryRun: true,
            flags: [
                AgentControlFlagSpec(name: "name", type: "string", required: true, description: "Quicklink name"),
                AgentControlFlagSpec(name: "url", type: "string", required: true, description: "Allowed URL template")
            ]
        ),
        AgentControlCommandSpec(
            id: "quicklinks.delete", tier: .write,
            summary: "Delete a quicklink by ID (requires --yes)",
            requiresYes: true, supportsDryRun: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "yes", type: "bool", required: true, description: "Confirm deletion")
            ]
        ),
        AgentControlCommandSpec(
            id: "clipboard.copy", tier: .write,
            summary: "Copy text to the clipboard (optional --concealed)",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                AgentControlFlagSpec(name: "text", type: "string", description: "Text to copy"),
                AgentControlFlagSpec(name: "concealed", type: "bool", description: "Mark entry concealed")
            ]
        ),
        AgentControlCommandSpec(
            id: "clipboard.pin", tier: .write,
            summary: "Pin a clipboard entry",
            supportsDryRun: true,
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "clipboard.unpin", tier: .write,
            summary: "Unpin a clipboard entry",
            supportsDryRun: true,
            flags: [idFlag]
        ),
        AgentControlCommandSpec(
            id: "clipboard.clean-url", tier: .write,
            summary: "Strip tracking parameters from a URL",
            flags: [AgentControlFlagSpec(name: "url", type: "string", required: true, description: "URL to clean")]
        ),
        AgentControlCommandSpec(
            id: "focus.start", tier: .write,
            summary: "Start the Focus Timer",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "minutes", type: "int", description: "Optional duration in minutes")]
        ),
        AgentControlCommandSpec(id: "focus.pause", tier: .write, summary: "Pause the Focus Timer", supportsDryRun: true),
        AgentControlCommandSpec(
            id: "focus.resume", tier: .write, summary: "Resume the Focus Timer", supportsDryRun: true
        ),
        AgentControlCommandSpec(id: "focus.stop", tier: .write, summary: "Stop the Focus Timer", supportsDryRun: true),
        AgentControlCommandSpec(
            id: "rooms.switch", tier: .write,
            summary: "Switch to a saved room by ID or name",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "Room ID/name")]
        ),
        AgentControlCommandSpec(
            id: "rooms.previous", tier: .write, summary: "Return to the previous room", supportsDryRun: true
        ),
        AgentControlCommandSpec(
            id: "rooms.tidy", tier: .write, summary: "Tidy windows in the active room", supportsDryRun: true
        ),
        AgentControlCommandSpec(
            id: "layouts.apply", tier: .write,
            summary: "Apply a saved window layout by ID or name",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "Layout ID/name")]
        ),
        AgentControlCommandSpec(
            id: "window.move", tier: .write,
            summary: "Move or resize a window to a preset or bounds",
            supportsDryRun: true,
            flags: [
                idFlag,
                AgentControlFlagSpec(name: "placement", type: "string", required: true,
                                     description: "Preset or x,y,w,h")
            ]
        ),
        AgentControlCommandSpec(
            id: "dictation.start", tier: .write,
            summary: "Start live dictation",
            supportsDryRun: true, featureGate: "dictation"
        ),
        AgentControlCommandSpec(
            id: "dictation.stop", tier: .write,
            summary: "Stop live dictation",
            supportsDryRun: true, featureGate: "dictation"
        ),
        AgentControlCommandSpec(
            id: "dictation.cancel", tier: .write,
            summary: "Cancel active dictation",
            supportsDryRun: true, featureGate: "dictation"
        ),
        AgentControlCommandSpec(
            id: "system.volume", tier: .write,
            summary: "Set system output volume (0-100)",
            supportsDryRun: true, featureGate: "systemActions",
            flags: [AgentControlFlagSpec(name: "level", type: "int", required: true, description: "0 to 100")]
        ),
        AgentControlCommandSpec(
            id: "system.mute", tier: .write,
            summary: "Mute or unmute system audio output",
            supportsDryRun: true, featureGate: "systemActions",
            flags: [AgentControlFlagSpec(name: "state", type: "string", required: true, description: "on|off")]
        ),

        // Tier 3 — UI, External & AI Actions
        AgentControlCommandSpec(
            id: "palette.open", tier: .ui,
            summary: "Open the szcast palette UI",
            supportsDryRun: true,
            flags: [
                AgentControlFlagSpec(name: "mode", type: "string", description: "Optional palette mode"),
                AgentControlFlagSpec(name: "query", type: "string", description: "Optional search query")
            ]
        ),
        AgentControlCommandSpec(
            id: "quicklink.open", tier: .ui,
            summary: "Open a quicklink URL in the target app or browser",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "ID or name")]
        ),
        AgentControlCommandSpec(
            id: "app.open", tier: .ui,
            summary: "Launch or focus an app by bundle ID or name",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "Bundle/name")]
        ),
        AgentControlCommandSpec(
            id: "shortcut.run", tier: .ui,
            summary: "Run an Apple Shortcut by ID or name",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "Shortcut name")]
        ),
        AgentControlCommandSpec(
            id: "command.run", tier: .ui,
            summary: "Run an allowlisted command ID (hard-denied commands blocked)",
            supportsDryRun: true,
            flags: [AgentControlFlagSpec(name: "target", type: "string", required: true, description: "Command ID")]
        ),
        AgentControlCommandSpec(
            id: "ai.prompt", tier: .ai,
            summary: "Run a workflow AI prompt via the configured provider",
            supportsDryRun: true, supportsStdin: true,
            flags: [
                AgentControlFlagSpec(name: "text", type: "string", description: "Prompt text"),
                AgentControlFlagSpec(name: "model", type: "string", description: "Optional model override")
            ]
        )
    ]

    private static let commandsByID: [String: AgentControlCommandSpec] = Dictionary(
        uniqueKeysWithValues: commands.map { ($0.id, $0) }
    )

    public static func command(named raw: String) -> AgentControlCommandSpec? {
        commandsByID[normalizeCommandID(raw)]
    }

    public static func schemaJSON(for commandID: String? = nil) -> JSONValue {
        if let commandID, !commandID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = normalizeCommandID(commandID)
            guard let spec = commandsByID[normalized] else {
                return .object([
                    "found": .bool(false),
                    "command": .string(normalized)
                ])
            }
            return .object([
                "protocolVersion": .int(Int64(AgentControlProtocol.version)),
                "found": .bool(true),
                "command": encodeSpec(spec)
            ])
        }
        return .object([
            "protocolVersion": .int(Int64(AgentControlProtocol.version)),
            "commands": .array(commands.map(encodeSpec)),
            "exitCodes": .array(AgentControlExitCode.allCases.map { code in
                .object([
                    "code": .int(Int64(code.rawValue)),
                    "name": .string(String(describing: code))
                ])
            })
        ])
    }

    private static func encodeSpec(_ spec: AgentControlCommandSpec) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(spec.id),
            "domain": .string(spec.domain),
            "verb": .string(spec.verb),
            "tier": .string(spec.tier.rawValue),
            "summary": .string(spec.summary),
            "requiresYes": .bool(spec.requiresYes),
            "supportsDryRun": .bool(spec.supportsDryRun),
            "supportsStdin": .bool(spec.supportsStdin),
            "flags": .array(spec.flags.map { flag in
                var f: [String: JSONValue] = [
                    "name": .string(flag.name),
                    "type": .string(flag.type),
                    "required": .bool(flag.required),
                    "description": .string(flag.description)
                ]
                if let def = flag.defaultValue {
                    f["default"] = .string(def)
                }
                return .object(f)
            }),
            "examples": .array(spec.examples.map(JSONValue.string))
        ]
        if let gate = spec.featureGate {
            obj["featureGate"] = .string(gate)
        }
        return .object(obj)
    }
}
