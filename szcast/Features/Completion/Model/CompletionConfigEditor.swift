import Foundation

/// Standard file locations and display helpers for contextual completion configuration.
enum CompletionConfigPaths {
    static func defaultGlobalJSONURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".config/szcast/completion.json")
    }

    static func defaultGlobalTOMLURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".config/szcast/completion.toml")
    }

    static func defaultTabtypeGlobalTOMLURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".config/tabtype/config.toml")
    }

    static func defaultTabtypeGlobalJSONURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".config/tabtype/config.json")
    }

    static func displayPath(
        _ url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let home = homeDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == home {
            return "~"
        }
        let prefix = home.hasSuffix("/") ? home : home + "/"
        if path.hasPrefix(prefix) {
            return "~/" + path.dropFirst(prefix.count)
        }
        return path
    }
}

/// Errors emitted while validating or updating the global JSON completion configuration.
enum CompletionConfigEditorError: Error, Equatable, Sendable {
    case readOnlyTOMLActive
    case invalidExistingJSON(String)
    case invalidTrigger
    case invalidHexColor
    case serializationFailed

    var userMessage: String {
        switch self {
        case .readOnlyTOMLActive:
            "Global TOML config is active. Edit that file directly or switch to JSON to change settings here."
        case .invalidExistingJSON(let detail):
            "Couldn't update completion.json because the existing file is invalid: \(detail)"
        case .invalidTrigger:
            "Enter a trigger between 1 and 8 characters with no spaces."
        case .invalidHexColor:
            "Enter a 6-digit hex color such as #FF5A5F."
        case .serializationFailed:
            "Couldn't format the completion configuration as JSON."
        }
    }
}

/// Toggle and order state for one built-in completion category in Settings.
struct CompletionCategoryToggleState: Equatable, Sendable, Identifiable {
    let category: CompletionCategory
    var isEnabled: Bool

    var id: CompletionCategory { category }
}

enum CompletionDiagnosticSeverity: Equatable, Sendable {
    case ok
    case info
    case warning
}

/// Pure status entry rendered in the Completion Diagnostics card.
struct CompletionDiagnosticSummary: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let status: String
    let detail: String?
    let severity: CompletionDiagnosticSeverity
}

/// Pure JSON config editor, category serializer, and diagnostics helper for Completion Settings.
enum CompletionConfigEditor {
    static let maxTriggerLength = 8

    static func sanitizedTrigger(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.count <= maxTriggerLength,
            !trimmed.contains(where: \.isWhitespace)
        else { return nil }
        return trimmed
    }

    static func normalizedHexColor(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard value.count == 6,
            value.unicodeScalars.allSatisfy({
                (0x30...0x39).contains($0.value)
                    || (0x41...0x46).contains($0.value)
                    || (0x61...0x66).contains($0.value)
            })
        else { return nil }
        return "#\(value.uppercased())"
    }

    static func loadJSONObject(from data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        if let text = String(data: data, encoding: .utf8),
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return [:]
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CompletionConfigEditorError.invalidExistingJSON(error.localizedDescription)
        }
        guard let object = parsed as? [String: Any] else {
            throw CompletionConfigEditorError.invalidExistingJSON("Top-level JSON value must be an object.")
        }
        return object
    }

    static func updateJSON(
        existingData: Data?,
        isGlobalReadOnlyInGUI: Bool,
        mutate: (inout [String: Any]) throws -> Void
    ) throws -> Data {
        guard !isGlobalReadOnlyInGUI else {
            throw CompletionConfigEditorError.readOnlyTOMLActive
        }
        var root = try loadJSONObject(from: existingData)
        try mutate(&root)
        return try encodeJSONObject(root)
    }

    static func setTrigger(
        _ rawTrigger: String,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        guard let trigger = sanitizedTrigger(rawTrigger) else {
            throw CompletionConfigEditorError.invalidTrigger
        }
        return try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["trigger"] = trigger
        }
    }

    static func setPopupPosition(
        _ position: CompletionPopupPosition,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["popup_position"] = position.rawValue
        }
    }

    static func setCaseSensitive(
        _ enabled: Bool,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["case_sensitive"] = enabled
        }
    }

    static func setMaxBranchAgeDays(
        _ days: Int,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        let clamped = max(0, days)
        return try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["max_branch_age_days"] = clamped
        }
    }

    static func setSkillInsertionMode(
        _ mode: CompletionSkillInsertionMode,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["skill_insertion_mode"] = mode.rawValue
        }
    }

    static func setAppearance(
        _ appearance: CompletionAppearance,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        var candidate = appearance
        if candidate.material == .solid, let rawHex = candidate.fontColorHex {
            let trimmed = rawHex.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                candidate.fontColorHex = nil
            } else if let normalized = normalizedHexColor(trimmed) {
                candidate.fontColorHex = normalized
            } else {
                throw CompletionConfigEditorError.invalidHexColor
            }
        } else if candidate.material == .glass {
            candidate.fontColorHex = nil
        }

        let clamped = candidate.clamped().value
        return try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            applyAppearance(clamped, into: &root)
        }
    }

    static func applyAppearance(_ appearance: CompletionAppearance, into root: inout [String: Any]) {
        // Mirror CompletionConfig.resolve: nested "appearance" wins over flat keys in the same file.
        if var nested = root["appearance"] as? [String: Any] {
            for flatKey in CompletionConfig.flatAppearanceKeys {
                root.removeValue(forKey: flatKey)
            }
            for alias in CompletionConfig.camelCaseAppearanceAliases {
                nested.removeValue(forKey: alias)
            }
            writeAppearanceFields(appearance, into: &nested)
            root["appearance"] = nested
        } else {
            root.removeValue(forKey: "appearance")
            for flatKey in CompletionConfig.flatAppearanceKeys {
                root.removeValue(forKey: flatKey)
            }
            writeAppearanceFields(appearance, into: &root)
        }
    }

    private static func writeAppearanceFields(_ appearance: CompletionAppearance, into target: inout [String: Any]) {
        target["material"] = appearance.material.rawValue
        target["solid_tone"] = appearance.solidTone.rawValue
        target["font_size"] = appearance.fontSize
        target["row_padding"] = appearance.rowPadding
        target["row_height"] = appearance.rowHeight
        target["badge_palette"] = appearance.badgePalette.rawValue
        target["popup_width"] = appearance.popupWidth
        target["detail_width"] = appearance.detailWidth
        if appearance.material == .solid, let hex = appearance.fontColorHex {
            target["font_color_hex"] = hex
        } else {
            target.removeValue(forKey: "font_color_hex")
            target.removeValue(forKey: "font_color")
            target.removeValue(forKey: "fontColorHex")
        }
    }

    static func categoryStates(from config: CompletionResolvedConfig) -> [CompletionCategoryToggleState] {
        guard let providers = config.providers else {
            return CompletionCategory.allCases.map {
                CompletionCategoryToggleState(category: $0, isEnabled: true)
            }
        }

        var ordered: [CompletionCategory] = []
        var seen: Set<CompletionCategory> = []
        for entry in providers {
            guard let source = resolveBuiltInSource(entry),
                let category = source.browserCategory,
                seen.insert(category).inserted
            else { continue }
            ordered.append(category)
        }

        var states = ordered.map { CompletionCategoryToggleState(category: $0, isEnabled: true) }
        for category in CompletionCategory.allCases where !seen.contains(category) {
            states.append(CompletionCategoryToggleState(category: category, isEnabled: false))
        }
        return states
    }

    static func orderedVisibleCategories(
        from config: CompletionResolvedConfig,
        allowedSources: Set<CompletionSourceID>?
    ) -> [CompletionCategory] {
        guard let allowedSources else { return CompletionCategory.allCases }
        return categoryStates(from: config)
            .filter { $0.isEnabled }
            .map(\.category)
            .filter { category in
                category.sourceIDs.contains { allowedSources.contains($0) }
            }
    }

    static func extraProviderEntries(from providers: [String]?) -> [String] {
        guard let providers else { return [] }
        var extras: [String] = []
        var seen: Set<String> = []
        for entry in providers {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if resolveBuiltInSource(trimmed) == nil {
                let key = trimmed.lowercased()
                if seen.insert(key).inserted {
                    extras.append(trimmed)
                }
            }
        }
        return extras
    }

    static func serializeProviders(
        categories: [CompletionCategoryToggleState],
        extraEntries: [String],
        existingProviders: [String]? = nil
    ) -> [String] {
        var existingByCategory: [CompletionCategory: [String]] = [:]
        if let existingProviders {
            for entry in existingProviders {
                let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                    let source = resolveBuiltInSource(trimmed),
                    let category = source.browserCategory
                else { continue }
                existingByCategory[category, default: []].append(trimmed)
            }
        }

        var result: [String] = []
        var seen: Set<String> = []
        for state in categories where state.isEnabled {
            let tokens = existingByCategory[state.category].flatMap { $0.isEmpty ? nil : $0 }
                ?? canonicalTokens(for: state.category)
            for token in tokens {
                let key = token.lowercased()
                if seen.insert(key).inserted {
                    result.append(token)
                }
            }
        }
        for entry in extraEntries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func setProviders(
        _ categories: [CompletionCategoryToggleState],
        existingProviders: [String]?,
        in data: Data?,
        isGlobalReadOnlyInGUI: Bool
    ) throws -> Data {
        let extras = extraProviderEntries(from: existingProviders)
        let serialized = serializeProviders(
            categories: categories,
            extraEntries: extras,
            existingProviders: existingProviders)
        return try updateJSON(existingData: data, isGlobalReadOnlyInGUI: isGlobalReadOnlyInGUI) { root in
            root["providers"] = serialized
        }
    }

    static func moveCategory(
        at index: Int,
        by delta: Int,
        in list: [CompletionCategoryToggleState]
    ) -> [CompletionCategoryToggleState] {
        let destination = index + delta
        guard list.indices.contains(index), list.indices.contains(destination), destination != index else {
            return list
        }
        var updated = list
        updated.swapAt(index, destination)
        return updated
    }

    static func reorderCategory(
        from sourceIndex: Int,
        to destinationIndex: Int,
        in list: [CompletionCategoryToggleState]
    ) -> [CompletionCategoryToggleState] {
        guard list.indices.contains(sourceIndex),
            list.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else {
            return list
        }
        var updated = list
        let item = updated.remove(at: sourceIndex)
        updated.insert(item, at: destinationIndex)
        return updated
    }

    static func starterJSONData(trigger: String = CompletionTriggerDetector.defaultTrigger) throws -> Data {
        let safeTrigger = sanitizedTrigger(trigger) ?? CompletionTriggerDetector.defaultTrigger
        let root: [String: Any] = [
            "trigger": safeTrigger,
            "popup_position": CompletionPopupPosition.auto.rawValue,
            "appearance": [
                "material": CompletionMaterial.glass.rawValue,
                "solid_tone": CompletionSolidTone.dark.rawValue,
                "font_size": 13,
                "row_padding": 6,
                "row_height": 30,
                "badge_palette": CompletionBadgePalette.minimal.rawValue,
                "popup_width": 460,
                "detail_width": 260
            ],
            "snippets": []
        ]
        return try encodeJSONObject(root)
    }

    static func writeAtomically(
        _ data: Data,
        to url: URL,
        fileManager: FileManager = .default
    ) throws {
        // Follow symlinks so dotfile-managed completion.json stays a symlink instead of being replaced.
        let targetURL = url.resolvingSymlinksInPath()
        let directory = targetURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: targetURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
    }

    static func buildDiagnostics(
        isEnabled: Bool,
        accessibilityTrusted: Bool,
        isSecureInputPaused: Bool,
        activeRemoteHost: String?,
        rexHostCount: Int,
        customProviderCount: Int,
        configWarningCount: Int
    ) -> [CompletionDiagnosticSummary] {
        let secureStatus = isSecureInputPaused
            ? CompletionDiagnosticSummary(
                id: "secure-input",
                title: "Secure Input",
                status: "Paused",
                detail: "Completions are paused while macOS Secure Input is active.",
                severity: .warning)
            : CompletionDiagnosticSummary(
                id: "secure-input",
                title: "Secure Input",
                status: "Ready",
                detail: "Not blocked by a password field or Secure Input lock.",
                severity: .ok)

        let axSeverity: CompletionDiagnosticSeverity = accessibilityTrusted
            ? .ok
            : (isEnabled ? .warning : .info)
        let axStatus = CompletionDiagnosticSummary(
            id: "accessibility",
            title: "Accessibility",
            status: accessibilityTrusted ? "Granted" : "Needed",
            detail: accessibilityTrusted
                ? "Allows detecting your trigger and inserting completions."
                : "Needed before the trigger works in other apps.",
            severity: axSeverity)

        let providerStatus = CompletionDiagnosticSummary(
            id: "providers",
            title: "Custom providers",
            status: "\(customProviderCount)",
            detail: customProviderCount == 0
                ? "No custom shell providers configured."
                : "Loaded from your completion config files.",
            severity: .info)

        let remoteStatus: CompletionDiagnosticSummary
        if let activeRemoteHost, !activeRemoteHost.isEmpty {
            remoteStatus = CompletionDiagnosticSummary(
                id: "remote",
                title: "Remote session",
                status: activeRemoteHost,
                detail: "Using remote Mac project sources; laptop files stay separate.",
                severity: .info)
        } else {
            remoteStatus = CompletionDiagnosticSummary(
                id: "remote",
                title: "Remote session",
                status: "Local",
                detail: rexHostCount == 0
                    ? "No Rex remote host mappings configured."
                    : "\(rexHostCount) Rex remote host mapping(s) configured.",
                severity: .ok)
        }

        let warningStatus = CompletionDiagnosticSummary(
            id: "warnings",
            title: "Config warnings",
            status: "\(configWarningCount)",
            detail: configWarningCount == 0
                ? "All loaded config layers parsed cleanly."
                : "Check the warnings listed under Config file.",
            severity: configWarningCount == 0 ? .ok : .warning)

        return [secureStatus, axStatus, providerStatus, remoteStatus, warningStatus]
    }

    private static func resolveBuiltInSource(_ raw: String) -> CompletionSourceID? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("custom:") else { return nil }
        return CompletionSourceID.resolveScope(trimmed, customScopes: [:])
    }

    private static func canonicalTokens(for category: CompletionCategory) -> [String] {
        switch category {
        case .recent: ["recent"]
        case .files: ["file", "path"]
        case .app: ["app"]
        case .manual: ["user", "url"]
        case .skills: ["skill"]
        case .git: ["git"]
        case .docs: ["doc"]
        case .scripts: ["npm", "make", "script"]
        }
    }

    private static func encodeJSONObject(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw CompletionConfigEditorError.serializationFailed
        }
        var data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }
}

extension CompletionPopupPosition {
    var settingsLabel: String {
        switch self {
        case .auto: "Auto (follow caret)"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .center: "Center"
        case .bottomCenter: "Bottom center"
        }
    }
}

extension CompletionMaterial {
    var settingsLabel: String {
        switch self {
        case .glass: "Glass"
        case .solid: "Solid"
        }
    }
}

extension CompletionSolidTone {
    var settingsLabel: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        }
    }
}

extension CompletionBadgePalette {
    var settingsLabel: String {
        switch self {
        case .minimal: "Minimal"
        case .pastel: "Pastel"
        case .saturated: "Saturated"
        }
    }
}
