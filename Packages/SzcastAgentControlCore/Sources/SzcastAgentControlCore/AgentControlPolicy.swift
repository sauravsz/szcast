import Foundation

public struct AgentControlSettingsSnapshot: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let allowRead: Bool
    public let allowWrite: Bool
    public let allowUIActions: Bool
    public let allowAI: Bool
    public let disabledFeatures: Set<String>

    public init(
        enabled: Bool,
        allowRead: Bool,
        allowWrite: Bool,
        allowUIActions: Bool,
        allowAI: Bool,
        disabledFeatures: Set<String> = []
    ) {
        self.enabled = enabled
        self.allowRead = allowRead
        self.allowWrite = allowWrite
        self.allowUIActions = allowUIActions
        self.allowAI = allowAI
        self.disabledFeatures = disabledFeatures
    }

    public static let allDisabled = AgentControlSettingsSnapshot(
        enabled: false,
        allowRead: false,
        allowWrite: false,
        allowUIActions: false,
        allowAI: false
    )

    public static let readOnlyDefault = AgentControlSettingsSnapshot(
        enabled: true,
        allowRead: true,
        allowWrite: false,
        allowUIActions: false,
        allowAI: false
    )

    public static let allEnabled = AgentControlSettingsSnapshot(
        enabled: true,
        allowRead: true,
        allowWrite: true,
        allowUIActions: true,
        allowAI: true
    )
}

/// Pure authorization evaluator enforcing hard deny-list, master switch, tier flags, and `--yes`.
public enum AgentControlPolicy {
    public static func evaluate(
        command rawCommand: String,
        args: [String: JSONValue] = [:],
        dryRun: Bool = false,
        settings: AgentControlSettingsSnapshot
    ) -> AgentControlError? {
        let normalized = AgentControlCatalog.normalizeCommandID(rawCommand)

        // 1. Immutable hard deny-list (no Settings or dry-run override).
        if AgentControlCatalog.isHardDenied(normalized) {
            return hardDeniedError(identifier: normalized)
        }
        if normalized == "command.run", let target = args["target"]?.stringValue,
           AgentControlCatalog.isHardDenied(target) {
            return hardDeniedError(identifier: target)
        }

        // 2. Command must exist in the declarative catalog.
        guard let spec = AgentControlCatalog.command(named: normalized) else {
            return AgentControlError(
                code: .invalidInput,
                message: "Unknown command '\(rawCommand)'.",
                suggestedFix: "Run 'szcast-cli schema' to list supported commands and flags."
            )
        }

        // 3. Tier 0 discovery commands are always permitted.
        if spec.tier == .discovery {
            return nil
        }

        // 4. Master switch gates all non-discovery commands.
        guard settings.enabled else {
            return AgentControlError(
                code: .agentControlDisabled,
                message: "Agent CLI control is disabled in szcast Settings.",
                suggestedFix: "Enable 'Agent CLI' under szcast Settings -> Agent CLI."
            )
        }

        // 5. Tier flags gate read, write, UI, and AI surfaces independently.
        switch spec.tier {
        case .discovery:
            return nil
        case .read:
            guard settings.allowRead else {
                return tierDisabledError(label: "Allow read actions", allowDryRunHint: false)
            }
        case .write:
            if dryRun && settings.allowRead {
                break
            }
            guard settings.allowWrite else {
                return tierDisabledError(label: "Allow write actions", allowDryRunHint: spec.supportsDryRun)
            }
        case .ui:
            if dryRun && settings.allowRead {
                break
            }
            guard settings.allowUIActions else {
                return tierDisabledError(label: "Allow UI & external actions", allowDryRunHint: spec.supportsDryRun)
            }
        case .ai:
            if dryRun && settings.allowRead {
                break
            }
            guard settings.allowAI else {
                return tierDisabledError(label: "Allow AI prompts", allowDryRunHint: spec.supportsDryRun)
            }
        }

        // 6. Feature gate check.
        if let gate = spec.featureGate, settings.disabledFeatures.contains(gate) {
            return AgentControlError(
                code: .featureDisabled,
                message: "Feature '\(gate)' is disabled in szcast Settings.",
                suggestedFix: "Enable '\(gate)' in szcast Settings before calling '\(spec.id)'."
            )
        }

        // 7. Destructive actions require explicit `--yes` unless running with `--dry-run`.
        if spec.requiresYes && !dryRun && args["yes"]?.boolValue != true {
            return AgentControlError(
                code: .missingConfirmation,
                message: "'\(spec.id)' requires explicit confirmation with --yes.",
                suggestedFix: "Re-run with --yes to execute, or pass --dry-run to preview."
            )
        }

        return nil
    }

    private static func hardDeniedError(identifier: String) -> AgentControlError {
        AgentControlError(
            code: .hardDenied,
            message: "'\(identifier)' is permanently blocked by the szcast Agent CLI security policy.",
            suggestedFix: "Use the szcast app UI directly; secrets, credentials, shell, and quit cannot be automated."
        )
    }

    private static func tierDisabledError(label: String, allowDryRunHint: Bool) -> AgentControlError {
        let fix = allowDryRunHint
            ? "Enable '\(label)' under szcast Settings -> Agent CLI, or retry with --dry-run."
            : "Enable '\(label)' under szcast Settings -> Agent CLI."
        return AgentControlError(
            code: .tierDisabled,
            message: "Required permission '\(label)' is disabled in szcast Settings.",
            suggestedFix: fix
        )
    }
}
