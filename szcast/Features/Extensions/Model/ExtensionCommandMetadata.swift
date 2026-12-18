import Foundation

/// Authoritative provenance of an installed extension without persisting raw URLs or local paths.
enum ExtensionSourceIdentity: Codable, Sendable, Equatable, Hashable {
    case store(handle: String, listingID: String?)
    case github(owner: String, repository: String, path: String, ref: String)
    case localUnverified
    case unverified

    var isVerifiedStore: Bool {
        if case .store(let handle, _) = self {
            return !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    var displayLabel: String {
        switch self {
        case .store(let handle, _):
            return handle.isEmpty ? "Raycast Store" : "Raycast Store (\(handle))"
        case .github(let owner, let repository, _, _):
            return "GitHub (\(owner)/\(repository))"
        case .localUnverified, .unverified:
            return "Local / Unverified"
        }
    }
}

enum ExtensionUnattendedMode: String, Codable, Sendable, Equatable, Hashable {
    case background
    case menuBar
}

/// Canonical unattended capability revision; any mode or interval change invalidates prior grants.
struct ExtensionCapabilityRevision: Codable, Sendable, Equatable, Hashable {
    let modeRaw: String
    let intervalSeconds: TimeInterval?
}

/// Identity tuple binding unattended permission to owner, provenance, command, mode, and schedule.
struct ExtensionGrantKey: Codable, Sendable, Equatable, Hashable {
    let ownerID: String
    let sourceIdentity: ExtensionSourceIdentity
    let commandID: String
    let unattendedMode: ExtensionUnattendedMode
    let capabilityRevision: ExtensionCapabilityRevision
}

/// Pure provenance and grant reuse policy.
enum ExtensionGrantPolicy {
    /// Prior approval carries over only when provenance is established and the full grant key matches.
    static func canReuseApproval(stored: ExtensionGrantKey?, incoming: ExtensionGrantKey) -> Bool {
        guard let stored, incoming.sourceIdentity != .unverified else { return false }
        return stored == incoming
    }
}

/// What `updateCommandMetadata` wrote for one command, plus the scheduler's bookkeeping for it.
struct ExtensionCommandMetadata: Codable, Sendable, Equatable {
    /// Set by `updateCommandMetadata`, cleared by `null`; nil falls back to the manifest subtitle.
    var subtitle: String?
    /// Off until explicit user approval via prompt or Settings.
    var backgroundEnabled = false
    /// Set once the user has been asked about the schedule, so a decline is not re-asked.
    var backgroundAsked = false
    var lastRun: Date?
    var lastError: String?
    var consecutiveFailures = 0
    /// Off until the command runs once or is toggled; its schedule measures from the shared lastRun.
    var menuBarEnabled = false
    /// The last settled render, so a menu bar item comes back without executing the extension.
    var menuBarSnapshot: ExtensionMenuBarSnapshot?
    /// Authoritative provenance captured at grant/install reconciliation time.
    var sourceIdentity: ExtensionSourceIdentity?
    /// Grant key authorizing `backgroundEnabled`.
    var backgroundGrantKey: ExtensionGrantKey?
    /// Grant key authorizing `menuBarEnabled`.
    var menuBarGrantKey: ExtensionGrantKey?
    /// True when legacy persisted unattended flags failed closed awaiting explicit re-approval.
    var provenanceNeedsReapproval = false

    init() {}

    /// Each key decodes on its own, failing closed if persisted unattended flags lack provenance.
    init(from decoder: Decoder) throws {
        let record = try decoder.container(keyedBy: CodingKeys.self)
        subtitle = try record.decodeIfPresent(String.self, forKey: .subtitle)
        let decodedBackgroundEnabled =
            try record.decodeIfPresent(Bool.self, forKey: .backgroundEnabled) ?? false
        let decodedBackgroundAsked =
            try record.decodeIfPresent(Bool.self, forKey: .backgroundAsked) ?? false
        lastRun = try record.decodeIfPresent(Date.self, forKey: .lastRun)
        lastError = try record.decodeIfPresent(String.self, forKey: .lastError)
        consecutiveFailures = try record.decodeIfPresent(Int.self, forKey: .consecutiveFailures) ?? 0
        let decodedMenuBarEnabled =
            try record.decodeIfPresent(Bool.self, forKey: .menuBarEnabled) ?? false
        let decodedMenuBarSnapshot = try record.decodeIfPresent(
            ExtensionMenuBarSnapshot.self, forKey: .menuBarSnapshot)
        sourceIdentity = try record.decodeIfPresent(
            ExtensionSourceIdentity.self, forKey: .sourceIdentity)
        backgroundGrantKey = try record.decodeIfPresent(
            ExtensionGrantKey.self, forKey: .backgroundGrantKey)
        menuBarGrantKey = try record.decodeIfPresent(
            ExtensionGrantKey.self, forKey: .menuBarGrantKey)
        var needsReapproval =
            try record.decodeIfPresent(Bool.self, forKey: .provenanceNeedsReapproval) ?? false

        if decodedBackgroundEnabled
            && (backgroundGrantKey == nil || backgroundGrantKey?.sourceIdentity == .unverified)
        {
            backgroundEnabled = false
            backgroundAsked = false
            backgroundGrantKey = nil
            needsReapproval = true
        } else {
            backgroundEnabled = decodedBackgroundEnabled
            backgroundAsked = decodedBackgroundAsked
        }

        if decodedMenuBarEnabled
            && (menuBarGrantKey == nil || menuBarGrantKey?.sourceIdentity == .unverified)
        {
            menuBarEnabled = false
            menuBarSnapshot = nil
            menuBarGrantKey = nil
            needsReapproval = true
        } else {
            menuBarEnabled = decodedMenuBarEnabled
            menuBarSnapshot = decodedMenuBarSnapshot
        }

        provenanceNeedsReapproval = needsReapproval
    }
}
