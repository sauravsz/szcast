import Foundation

/// File format supported by layered contextual completion configuration.
enum CompletionConfigFormat: String, Codable, Sendable {
    case toml
    case json
}

/// Prefix family allowing `tabtype` drop-in compatibility alongside native `szcast` files.
enum CompletionConfigPrefix: String, Codable, Sendable {
    case tabtype
    case szcast
}

/// Precedence layers from lowest (`global`) to highest (`projectLocal`).
enum CompletionConfigLayer: String, CaseIterable, Codable, Sendable {
    case global
    case globalLocal
    case project
    case mainCheckoutProjectLocal
    case projectLocal

    var isProjectLayer: Bool {
        switch self {
        case .project, .mainCheckoutProjectLocal, .projectLocal:
            true
        case .global, .globalLocal:
            false
        }
    }

    var isLocalProjectLayer: Bool {
        self == .mainCheckoutProjectLocal || self == .projectLocal
    }
}

/// Controls how selected file completions are formatted when inserted.
enum CompletionFileInsertionMode: String, CaseIterable, Codable, Sendable {
    case relative
    case absolute
    case atRelative = "at_relative"

    static func parse(_ raw: String) -> CompletionFileInsertionMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "relative":
            .relative
        case "absolute":
            .absolute
        case "at_relative", "atrelative", "at-relative":
            .atRelative
        default:
            nil
        }
    }
}

/// Structured diagnostic emitted while discovering, parsing, or merging completion configuration.
struct CompletionConfigWarning: Equatable, Sendable {
    let layer: CompletionConfigLayer?
    let filePath: String?
    let message: String

    init(layer: CompletionConfigLayer? = nil, filePath: String? = nil, message: String) {
        self.layer = layer
        self.filePath = filePath
        self.message = message
    }

    var formatted: String {
        var parts: [String] = []
        if let layer {
            parts.append("[\(layer.rawValue)]")
        }
        if let filePath, !filePath.isEmpty {
            parts.append((filePath as NSString).lastPathComponent)
        }
        parts.append(message)
        return parts.joined(separator: " ")
    }
}

/// Metadata identifying a discovered configuration file on disk.
struct CompletionConfigDiscoveredFile: Equatable, Sendable {
    let layer: CompletionConfigLayer
    let prefix: CompletionConfigPrefix
    let format: CompletionConfigFormat
    let url: URL
}

/// Raw parsed configuration source passed into `CompletionConfig.resolve(...)`.
struct CompletionConfigInput: Equatable, Sendable {
    let layer: CompletionConfigLayer
    let prefix: CompletionConfigPrefix
    let format: CompletionConfigFormat
    let filePath: String?
    let data: Data

    init(
        layer: CompletionConfigLayer,
        prefix: CompletionConfigPrefix = .szcast,
        format: CompletionConfigFormat,
        filePath: String? = nil,
        data: Data
    ) {
        self.layer = layer
        self.prefix = prefix
        self.format = format
        self.filePath = filePath
        self.data = data
    }
}

/// Raw shell-provider definition retained for CC-4 execution and registry binding.
struct CompletionRawProviderConfig: Equatable, Sendable, Identifiable {
    let id: String
    let label: String?
    let command: String?
    let mode: String?
    let ttl: Double?
    let debounce: Double?
    let scope: String?
    let badge: String?
    let description: String?
    let emptyHint: String?
}

/// Controls whether `@skill` completion inserts the `SKILL.md` path or the skill's frontmatter name.
enum CompletionSkillInsertionMode: String, CaseIterable, Codable, Sendable {
    case path
    case name

    static func parse(_ raw: String) -> Self? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "path", "file", "file_path", "filepath": .path
        case "name", "id", "title": .name
        default: nil
        }
    }
}

/// Fully merged, validated, and clamped configuration state consumed by `CompletionCoordinator`.
struct CompletionResolvedConfig: Equatable, Sendable {
    static let `default` = CompletionResolvedConfig()

    var trigger: String?
    var popupPosition: CompletionPopupPosition?
    var appPopupPositions: [String: CompletionPopupPosition]
    var fileInsertionMode: CompletionFileInsertionMode?
    var skillInsertionMode: CompletionSkillInsertionMode?
    var maxBranchAgeDays: Int?
    var caseSensitive: Bool?
    var providers: [String]?
    var includePaths: [String]?
    var appearance: CompletionAppearance
    var snippets: [CompletionSnippetRecord]
    private let globalSnippets: [CompletionSnippetRecord]
    var appSnippets: [String: [CompletionSnippetRecord]]
    var customProviders: [CompletionRawProviderConfig]
    var rexHosts: [RexHostMapping]
    var effectiveGlobalFormat: CompletionConfigFormat?
    var isGlobalReadOnlyInGUI: Bool
    var warnings: [CompletionConfigWarning]

    init(
        trigger: String? = nil,
        popupPosition: CompletionPopupPosition? = nil,
        appPopupPositions: [String: CompletionPopupPosition] = [:],
        fileInsertionMode: CompletionFileInsertionMode? = nil,
        skillInsertionMode: CompletionSkillInsertionMode? = nil,
        maxBranchAgeDays: Int? = nil,
        caseSensitive: Bool? = nil,
        providers: [String]? = nil,
        includePaths: [String]? = nil,
        appearance: CompletionAppearance = .init(),
        snippets: [CompletionSnippetRecord] = [],
        globalSnippets: [CompletionSnippetRecord]? = nil,
        appSnippets: [String: [CompletionSnippetRecord]] = [:],
        customProviders: [CompletionRawProviderConfig] = [],
        rexHosts: [RexHostMapping] = [],
        effectiveGlobalFormat: CompletionConfigFormat? = nil,
        isGlobalReadOnlyInGUI: Bool = false,
        warnings: [CompletionConfigWarning] = []
    ) {
        self.trigger = trigger
        self.popupPosition = popupPosition
        self.appPopupPositions = appPopupPositions
        self.fileInsertionMode = fileInsertionMode
        self.skillInsertionMode = skillInsertionMode
        self.maxBranchAgeDays = maxBranchAgeDays
        self.caseSensitive = caseSensitive
        self.providers = providers
        self.includePaths = includePaths
        self.appearance = appearance
        self.snippets = snippets
        self.globalSnippets = globalSnippets ?? snippets
        self.appSnippets = appSnippets
        self.customProviders = customProviders
        self.rexHosts = rexHosts
        self.effectiveGlobalFormat = effectiveGlobalFormat
        self.isGlobalReadOnlyInGUI = isGlobalReadOnlyInGUI
        self.warnings = warnings
    }

    /// Returns global/project snippets merged with app-scoped snippets for `bundleID` or `appName`.
    func snippets(
        forBundleID bundleID: String?,
        appName: String? = nil,
        includeProject: Bool = true
    ) -> [CompletionSnippetRecord] {
        let base = includeProject ? snippets : globalSnippets
        var matched: [CompletionSnippetRecord] = []
        if let appName, !appName.isEmpty {
            let nameMatched = appSnippets[appName]
                ?? appSnippets.first(where: { $0.key.caseInsensitiveCompare(appName) == .orderedSame })?.value
            if let nameMatched, !nameMatched.isEmpty {
                matched = CompletionConfig.mergeSnippets(base: matched, overlay: nameMatched)
            }
        }
        if let bundleID, !bundleID.isEmpty {
            let idMatched = appSnippets[bundleID]
                ?? appSnippets.first(where: { $0.key.caseInsensitiveCompare(bundleID) == .orderedSame })?.value
            if let idMatched, !idMatched.isEmpty {
                matched = CompletionConfig.mergeSnippets(base: matched, overlay: idMatched)
            }
        }
        guard !matched.isEmpty else { return base }
        return CompletionConfig.mergeSnippets(base: base, overlay: matched)
    }

    /// Returns the effective popup position for `bundleID`, falling back to global config and then `fallback`.
    func popupPosition(
        forBundleID bundleID: String?,
        default fallback: CompletionPopupPosition = .auto
    ) -> CompletionPopupPosition {
        if let bundleID, !bundleID.isEmpty {
            if let exact = appPopupPositions[bundleID] {
                return exact
            }
            if let insensitive = appPopupPositions.first(where: {
                $0.key.caseInsensitiveCompare(bundleID) == .orderedSame
            })?.value {
                return insensitive
            }
        }
        return popupPosition ?? fallback
    }

    /// Resolves `providers` allow-list into `CompletionSourceID` values (`nil` means unrestricted).
    func allowedSourceIDs(customScopes: [String: CompletionSourceID] = [:]) -> Set<CompletionSourceID>? {
        guard let providers else { return nil }
        var allowed: Set<CompletionSourceID> = []
        for entry in providers {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("custom:") {
                let suffix = String(lower.dropFirst("custom:".count))
                if !suffix.isEmpty {
                    allowed.insert(.custom(suffix))
                }
            } else if let resolved = CompletionSourceID.resolveScope(trimmed, customScopes: customScopes) {
                allowed.insert(resolved)
            } else {
                allowed.insert(.custom(lower))
            }
        }
        return allowed
    }
}

/// Pure layered config parser, policy enforcer, worktree resolver, and include-path confiner.
enum CompletionConfig {
    static let maxIncludePaths = 10

    static let camelCaseAppearanceAliases: Set<String> = [
        "solidTone",
        "fontSize",
        "fontColorHex",
        "rowPadding",
        "rowHeight",
        "badgePalette",
        "popupWidth",
        "detailWidth"
    ]

    static let flatAppearanceKeys: Set<String> = Set([
        "material",
        "solid_tone",
        "font_size",
        "font_color",
        "font_color_hex",
        "row_padding",
        "row_height",
        "badge_palette",
        "popup_width",
        "detail_width"
    ]).union(camelCaseAppearanceAliases)

    static let restrictedProjectKeys: Set<String> = Set([
        "trigger",
        "app_snippets",
        "popup_position",
        "app_popup_positions",
        "popup_position_by_app",
        "file_insertion_mode",
        "skill_insertion_mode",
        "appearance",
        "rex_hosts"
    ]).union(flatAppearanceKeys)

    private static let knownTopLevelKeys: Set<String> = Set([
        "trigger",
        "popup_position",
        "app_popup_positions",
        "popup_position_by_app",
        "file_insertion_mode",
        "skill_insertion_mode",
        "max_branch_age_days",
        "case_sensitive",
        "providers",
        "include_paths",
        "appearance",
        "snippets",
        "app_snippets",
        "custom_providers",
        "rex_hosts"
    ]).union(flatAppearanceKeys)

    /// Resolves layered inputs in strict precedence order with warnings for conflicts, restrictions, and bad syntax.
    static func resolve(
        inputs: [CompletionConfigInput],
        projectRoot: URL? = nil,
        resolveSymlinks: (String) -> String = defaultResolveSymlinks
    ) -> CompletionResolvedConfig {
        var warnings: [CompletionConfigWarning] = []
        var effectiveGlobalFormat: CompletionConfigFormat?

        // Determine winning files per (layer, prefix), enforcing TOML-wins-over-JSON and szcast-overrides-tabtype.
        var selectedByLayer: [CompletionConfigLayer: [CompletionConfigInput]] = [:]
        for layer in CompletionConfigLayer.allCases {
            var chosen: [CompletionConfigInput] = []
            var selectedPrefixes: Set<CompletionConfigPrefix> = []
            for prefix in [CompletionConfigPrefix.tabtype, .szcast] {
                let matches = inputs.filter { $0.layer == layer && $0.prefix == prefix }
                guard !matches.isEmpty else { continue }
                let tomlMatches = matches.filter { $0.format == .toml }
                let jsonMatches = matches.filter { $0.format == .json }
                if !tomlMatches.isEmpty && !jsonMatches.isEmpty {
                    for jsonMatch in jsonMatches {
                        warnings.append(
                            CompletionConfigWarning(
                                layer: layer,
                                filePath: jsonMatch.filePath,
                                message: "TOML config overrides JSON config in the same layer; ignoring JSON file"))
                    }
                    chosen.append(contentsOf: tomlMatches)
                    selectedPrefixes.insert(prefix)
                } else {
                    let winners = tomlMatches.isEmpty ? jsonMatches : tomlMatches
                    chosen.append(contentsOf: winners)
                    selectedPrefixes.insert(prefix)
                }
            }
            if selectedPrefixes.contains(.tabtype) && selectedPrefixes.contains(.szcast) {
                warnings.append(
                    CompletionConfigWarning(
                        layer: layer,
                        message: "Both tabtype and szcast config files exist; szcast overrides tabtype"))
            }
            selectedByLayer[layer] = chosen
        }

        if let globalLocalTOML = selectedByLayer[.globalLocal]?.first(where: { $0.format == .toml }) {
            effectiveGlobalFormat = .toml
            warnings.append(
                CompletionConfigWarning(
                    layer: .globalLocal,
                    filePath: globalLocalTOML.filePath,
                    message: "Global local TOML config is active; GUI editing is read-only to avoid silent overrides"))
        } else if let globalWinner = selectedByLayer[.global]?.last {
            effectiveGlobalFormat = globalWinner.format
        } else if let globalLocalWinner = selectedByLayer[.globalLocal]?.last {
            effectiveGlobalFormat = globalLocalWinner.format
        }

        var trigger: String?
        var popupPosition: CompletionPopupPosition?
        var appPopupPositions: [String: CompletionPopupPosition] = [:]
        var fileInsertionMode: CompletionFileInsertionMode?
        var skillInsertionMode: CompletionSkillInsertionMode?
        var maxBranchAgeDays: Int?
        var caseSensitive: Bool?
        var providers: [String]?
        var includePathsBase: [String]?
        var hasCommittedProjectIncludePaths = false
        var localIncludePaths: [String] = []
        var appearance = CompletionAppearance()
        var snippets: [CompletionSnippetRecord] = []
        var globalSnippets: [CompletionSnippetRecord] = []
        var appSnippets: [String: [CompletionSnippetRecord]] = [:]
        var customProviders: [CompletionRawProviderConfig] = []
        var rexHosts: [RexHostMapping] = []

        let normalizedProjectRoot = projectRoot.map { normalizeLexicalPath(resolveSymlinks($0.path)) }

        for layer in CompletionConfigLayer.allCases {
            for input in selectedByLayer[layer] ?? [] {
                let table: [String: CompletionTOMLValue]
                do {
                    table = try parseTable(data: input.data, format: input.format)
                } catch {
                    let formatLabel = input.format.rawValue.uppercased()
                    warnings.append(
                        CompletionConfigWarning(
                            layer: layer,
                            filePath: input.filePath,
                            message: "Skipped invalid \(formatLabel) config: \(error.localizedDescription)"))
                    continue
                }

                // Reject restricted keys in project layers (including flat appearance keys).
                for key in table.keys.sorted() where layer.isProjectLayer && restrictedProjectKeys.contains(key) {
                    warnings.append(
                        CompletionConfigWarning(
                            layer: layer,
                            filePath: input.filePath,
                            message: "Ignored restricted key '\(key)' in project layer"))
                }

                for key in table.keys.sorted() where !knownTopLevelKeys.contains(key) {
                    warnings.append(
                        CompletionConfigWarning(
                            layer: layer,
                            filePath: input.filePath,
                            message: "Ignored unknown key '\(key)'"))
                }

                if !layer.isProjectLayer {
                    if let raw = table["trigger"] {
                        if let str = raw.stringValue {
                            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                warnings.append(warning(layer, input, "Ignored empty 'trigger' value"))
                            } else {
                                trigger = CompletionTriggerDetector.normalizeTrigger(trimmed)
                            }
                        } else {
                            warnings.append(warning(layer, input, "Expected string for 'trigger'"))
                        }
                    }

                    if let raw = table["popup_position"] {
                        if let str = raw.stringValue, let parsed = parsePopupPosition(str) {
                            popupPosition = parsed
                        } else {
                            warnings.append(warning(layer, input, "Invalid 'popup_position' value"))
                        }
                    }

                    for dictKey in ["popup_position_by_app", "app_popup_positions"] {
                        if let raw = table[dictKey] {
                            guard let dict = raw.tableValue else {
                                warnings.append(warning(layer, input, "Expected table for '\(dictKey)'"))
                                continue
                            }
                            for (bundleID, value) in dict.sorted(by: { $0.key < $1.key }) {
                                let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !cleanID.isEmpty else {
                                    warnings.append(warning(layer, input, "Ignored empty bundle ID in '\(dictKey)'"))
                                    continue
                                }
                                if let str = value.stringValue, let parsed = parsePopupPosition(str) {
                                    let existingKey = appPopupPositions.keys.first {
                                        $0.caseInsensitiveCompare(cleanID) == .orderedSame
                                    } ?? cleanID
                                    appPopupPositions[existingKey] = parsed
                                } else if value.tableValue != nil {
                                    warnings.append(
                                        warning(
                                            layer, input,
                                            "Invalid nested table '\(cleanID)' in '\(dictKey)' — "
                                                + "quote bundle IDs like \"com.apple.Terminal\""))
                                } else {
                                    warnings.append(
                                        warning(layer, input, "Invalid popup position for app '\(cleanID)'"))
                                }
                            }
                        }
                    }

                    if let raw = table["file_insertion_mode"] {
                        if let str = raw.stringValue, let mode = CompletionFileInsertionMode.parse(str) {
                            fileInsertionMode = mode
                        } else {
                            warnings.append(warning(layer, input, "Invalid 'file_insertion_mode' value"))
                        }
                    }

                    if let raw = table["skill_insertion_mode"] {
                        if let str = raw.stringValue, let mode = CompletionSkillInsertionMode.parse(str) {
                            skillInsertionMode = mode
                        } else {
                            warnings.append(warning(layer, input, "Invalid 'skill_insertion_mode' value"))
                        }
                    }

                    // Apply flat appearance keys first, then nested [appearance] overrides them within the same file.
                    applyAppearanceFields(from: table, into: &appearance, layer: layer, input: input, warnings: &warnings)
                    if let rawAppearance = table["appearance"] {
                        if let appTable = rawAppearance.tableValue {
                            applyAppearanceFields(
                                from: appTable,
                                into: &appearance,
                                layer: layer,
                                input: input,
                                warnings: &warnings)
                        } else {
                            warnings.append(warning(layer, input, "Expected table for 'appearance'"))
                        }
                    }

                    if let rawHosts = table["rex_hosts"] {
                        mergeRexHosts(rawHosts, into: &rexHosts, input: input, warnings: &warnings)
                    }

                    if let rawAppSnippets = table["app_snippets"] {
                        let parsed = parseAppSnippets(
                            rawAppSnippets,
                            layer: layer,
                            input: input,
                            warnings: &warnings)
                        for (bundleID, records) in parsed {
                            let existingKey = appSnippets.keys.first {
                                $0.caseInsensitiveCompare(bundleID) == .orderedSame
                            } ?? bundleID
                            let existing = appSnippets[existingKey] ?? []
                            appSnippets[existingKey] = mergeSnippets(base: existing, overlay: records)
                        }
                    }
                }

                if let rawAge = table["max_branch_age_days"] {
                    if let days = rawAge.intValue {
                        if days < 0 {
                            warnings.append(
                                warning(layer, input, "'max_branch_age_days' \(days) clamped to minimum 0"))
                            maxBranchAgeDays = 0
                        } else {
                            maxBranchAgeDays = days
                        }
                    } else {
                        warnings.append(warning(layer, input, "Expected integer for 'max_branch_age_days'"))
                    }
                }

                if let rawCase = table["case_sensitive"] {
                    if let flag = rawCase.boolValue {
                        caseSensitive = flag
                    } else {
                        warnings.append(warning(layer, input, "Expected boolean for 'case_sensitive'"))
                    }
                }

                if let rawProviders = table["providers"] {
                    if let array = rawProviders.arrayValue {
                        var parsedProviders: [String] = []
                        parsedProviders.reserveCapacity(array.count)
                        for elem in array {
                            guard let str = elem.stringValue else {
                                warnings.append(warning(layer, input, "Skipped non-string entry in 'providers'"))
                                continue
                            }
                            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else {
                                warnings.append(warning(layer, input, "Skipped empty entry in 'providers'"))
                                continue
                            }
                            parsedProviders.append(trimmed)
                        }
                        providers = parsedProviders
                    } else {
                        warnings.append(warning(layer, input, "Expected array for 'providers'"))
                    }
                }

                if let rawIncludes = table["include_paths"] {
                    if let array = rawIncludes.arrayValue {
                        if let root = normalizedProjectRoot {
                            let validated = validateIncludePaths(
                                array,
                                projectRoot: root,
                                resolveSymlinks: resolveSymlinks,
                                layer: layer,
                                input: input,
                                warnings: &warnings)
                            if layer.isLocalProjectLayer {
                                localIncludePaths.append(contentsOf: validated)
                            } else {
                                includePathsBase = validated
                                if layer == .project {
                                    hasCommittedProjectIncludePaths = true
                                }
                            }
                        } else {
                            warnings.append(
                                warning(layer, input, "Ignored 'include_paths' because no project root is active"))
                        }
                    } else {
                        warnings.append(warning(layer, input, "Expected array for 'include_paths'"))
                    }
                }

                if let rawSnippets = table["snippets"] {
                    let parsed = parseSnippets(
                        rawSnippets,
                        source: .manual,
                        idPrefix: "config",
                        layer: layer,
                        input: input,
                        warnings: &warnings)
                    snippets = mergeSnippets(base: snippets, overlay: parsed)
                    // Preserve overridden global values before project layers replace them.
                    if !layer.isProjectLayer { globalSnippets = snippets }
                }

                if let rawCustom = table["custom_providers"] {
                    let parsed = parseCustomProviders(
                        rawCustom,
                        layer: layer,
                        input: input,
                        warnings: &warnings)
                    customProviders = mergeCustomProviders(base: customProviders, overlay: parsed)
                }
            }
        }

        // Resolve final include_paths: committed project list + mainCheckoutProjectLocal + worktreeProjectLocal, capped at 10.
        let finalIncludePaths: [String]?
        if hasCommittedProjectIncludePaths || includePathsBase != nil || !localIncludePaths.isEmpty {
            let combined = (includePathsBase ?? []) + localIncludePaths
            var deduped: [String] = []
            var seen: Set<String> = []
            for path in combined where seen.insert(path).inserted {
                if deduped.count >= maxIncludePaths {
                    warnings.append(
                        CompletionConfigWarning(
                            message: "'include_paths' exceeded maximum of \(maxIncludePaths) entries; ignoring extras"))
                    break
                }
                deduped.append(path)
            }
            finalIncludePaths = deduped
        } else {
            finalIncludePaths = nil
        }

        let clampedAppearance = appearance.clamped()
        for clampWarning in clampedAppearance.warnings {
            warnings.append(CompletionConfigWarning(message: "appearance: \(clampWarning)"))
        }

        return CompletionResolvedConfig(
            trigger: trigger,
            popupPosition: popupPosition,
            appPopupPositions: appPopupPositions,
            fileInsertionMode: fileInsertionMode,
            skillInsertionMode: skillInsertionMode,
            maxBranchAgeDays: maxBranchAgeDays,
            caseSensitive: caseSensitive,
            providers: providers,
            includePaths: finalIncludePaths,
            appearance: clampedAppearance.value,
            snippets: snippets,
            globalSnippets: globalSnippets,
            appSnippets: appSnippets,
            customProviders: customProviders,
            rexHosts: rexHosts,
            effectiveGlobalFormat: effectiveGlobalFormat,
            isGlobalReadOnlyInGUI: effectiveGlobalFormat == .toml,
            warnings: warnings)
    }

    // MARK: - Worktree Discovery

    /// Detects a linked git worktree from `<projectRoot>/.git` and returns the main checkout root without subprocesses.
    static func discoverMainCheckoutRoot(
        for projectRoot: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        let dotGitURL = projectRoot.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGitURL.path, isDirectory: &isDirectory),
            !isDirectory.boolValue,
            let rawContent = try? String(contentsOf: dotGitURL, encoding: .utf8)
        else { return nil }

        guard let firstLine = rawContent.split(whereSeparator: \.isNewline).first else { return nil }
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("gitdir:") else { return nil }
        let gitDirRaw = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !gitDirRaw.isEmpty else { return nil }

        let gitDirURL = resolveRelativeOrAbsolute(gitDirRaw, base: projectRoot)
        let commonDirFile = gitDirURL.appendingPathComponent("commondir")
        let candidateMain: URL?

        if let commonRaw = try? String(contentsOf: commonDirFile, encoding: .utf8),
            let commonLine = commonRaw.split(whereSeparator: \.isNewline).first
        {
            let commonTrimmed = commonLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !commonTrimmed.isEmpty {
                let commonGitDir = resolveRelativeOrAbsolute(commonTrimmed, base: gitDirURL)
                candidateMain = commonGitDir.lastPathComponent == ".git"
                    ? commonGitDir.deletingLastPathComponent()
                    : nil
            } else {
                candidateMain = nil
            }
        } else {
            let parent = gitDirURL.deletingLastPathComponent()
            let grandParent = parent.deletingLastPathComponent()
            if parent.lastPathComponent == "worktrees", grandParent.lastPathComponent == ".git" {
                candidateMain = grandParent.deletingLastPathComponent()
            } else {
                candidateMain = nil
            }
        }

        guard let mainRoot = candidateMain else { return nil }
        let resolvedMain = normalizeLexicalPath(defaultResolveSymlinks(mainRoot.path))
        let resolvedWorktree = normalizeLexicalPath(defaultResolveSymlinks(projectRoot.path))
        guard resolvedMain != resolvedWorktree else { return nil }
        return URL(fileURLWithPath: resolvedMain, isDirectory: true)
    }

    // MARK: - Path Resolution & Confinement

    /// Resolves symlinks for `path`, walking upward to the deepest existing ancestor when the tail does not yet exist.
    static func defaultResolveSymlinks(_ path: String) -> String {
        let standardized = normalizeLexicalPath(path)
        let fm = FileManager.default
        var current = standardized
        var tail: [String] = []

        while true {
            var statBuf = stat()
            if lstat(current, &statBuf) == 0 {
                let resolvedExisting = resolveExistingPath(current, fileManager: fm)
                if tail.isEmpty {
                    return normalizeLexicalPath(resolvedExisting)
                }
                let joined = tail.reversed().reduce(resolvedExisting) { base, component in
                    base == "/" ? "/\(component)" : "\(base)/\(component)"
                }
                return normalizeLexicalPath(joined)
            }
            let parent = (current as NSString).deletingLastPathComponent
            let leaf = (current as NSString).lastPathComponent
            if parent == current || parent.isEmpty {
                return standardized
            }
            if !leaf.isEmpty {
                tail.append(leaf)
            }
            current = parent
        }
    }

    private static func resolveExistingPath(_ path: String, fileManager: FileManager) -> String {
        var current = path
        var visited: Set<String> = []
        for _ in 0..<16 {
            if !visited.insert(current).inserted {
                break
            }
            let resolved = URL(fileURLWithPath: current).resolvingSymlinksInPath().path
            if resolved != current {
                return resolved
            }
            // Handle broken symlinks pointing outside the project root.
            if let dest = try? fileManager.destinationOfSymbolicLink(atPath: current) {
                let base = (current as NSString).deletingLastPathComponent
                let next = dest.hasPrefix("/") ? dest : (base == "/" ? "/\(dest)" : "\(base)/\(dest)")
                current = normalizeLexicalPath(next)
                continue
            }
            return resolved
        }
        return current
    }

    private static func validateIncludePaths(
        _ rawItems: [CompletionTOMLValue],
        projectRoot: String,
        resolveSymlinks: (String) -> String,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> [String] {
        var accepted: [String] = []
        for item in rawItems {
            guard let raw = item.stringValue else {
                warnings.append(warning(layer, input, "Skipped non-string entry in 'include_paths'"))
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\0") else {
                warnings.append(warning(layer, input, "Rejected empty or invalid entry in 'include_paths'"))
                continue
            }

            let candidatePath: String
            if trimmed.hasPrefix("/") {
                candidatePath = normalizeLexicalPath(trimmed)
            } else {
                if escapesLexicallyViaParent(trimmed) {
                    warnings.append(
                        warning(layer, input, "Rejected 'include_paths' entry escaping project root: '\(trimmed)'"))
                    continue
                }
                let joined = projectRoot == "/" ? "/\(trimmed)" : "\(projectRoot)/\(trimmed)"
                candidatePath = normalizeLexicalPath(joined)
            }

            let resolvedCandidate = normalizeLexicalPath(resolveSymlinks(candidatePath))
            guard isContained(resolvedCandidate, within: projectRoot) else {
                warnings.append(
                    warning(layer, input, "Rejected 'include_paths' entry outside project root: '\(trimmed)'"))
                continue
            }

            let relative = relativePath(of: resolvedCandidate, from: projectRoot)
            accepted.append(relative)
        }
        return accepted
    }

    private static func escapesLexicallyViaParent(_ relative: String) -> Bool {
        var depth = 0
        for component in relative.split(separator: "/") {
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                depth -= 1
                if depth < 0 { return true }
            } else {
                depth += 1
            }
        }
        return false
    }

    private static func isContained(_ path: String, within root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    private static func relativePath(of path: String, from root: String) -> String {
        if path == root { return "." }
        let prefix = root == "/" ? "/" : root + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    static func normalizeLexicalPath(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        var stack: [String] = []
        for component in path.split(separator: "/") {
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                if !stack.isEmpty && stack.last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
            } else {
                stack.append(String(component))
            }
        }
        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.isEmpty ? "." : stack.joined(separator: "/")
    }

    private static func resolveRelativeOrAbsolute(_ raw: String, base: URL) -> URL {
        let normalized: String
        if raw.hasPrefix("/") {
            normalized = normalizeLexicalPath(raw)
        } else {
            let basePath = base.path == "/" ? "" : base.path
            normalized = normalizeLexicalPath("\(basePath)/\(raw)")
        }
        return URL(fileURLWithPath: normalized, isDirectory: true)
    }

    // MARK: - Format Decoding

    private static func parseTable(data: Data, format: CompletionConfigFormat) throws -> [String: CompletionTOMLValue] {
        switch format {
        case .toml:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CompletionTOMLParseError(line: 1, column: 1, message: "File is not valid UTF-8")
            }
            return try CompletionTOMLParser.parse(text)
        case .json:
            let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            guard let dict = object as? [String: Any] else {
                throw CompletionTOMLParseError(line: 1, column: 1, message: "Top-level JSON value must be an object")
            }
            var table: [String: CompletionTOMLValue] = [:]
            table.reserveCapacity(dict.count)
            for (key, raw) in dict {
                if let converted = convertJSONValue(raw) {
                    table[key] = converted
                }
            }
            return table
        }
    }

    private static func convertJSONValue(_ raw: Any) -> CompletionTOMLValue? {
        if raw is NSNull {
            return nil
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let objCType = String(cString: number.objCType)
            if objCType == "f" || objCType == "d" {
                return .double(number.doubleValue)
            }
            return .int(number.intValue)
        }
        if let array = raw as? [Any] {
            return .array(array.compactMap(convertJSONValue))
        }
        if let dict = raw as? [String: Any] {
            var table: [String: CompletionTOMLValue] = [:]
            table.reserveCapacity(dict.count)
            for (key, val) in dict {
                if let converted = convertJSONValue(val) {
                    table[key] = converted
                }
            }
            return .table(table)
        }
        return nil
    }

    // MARK: - Field Parsers & Mergers

    private static func parsePopupPosition(_ raw: String) -> CompletionPopupPosition? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = CompletionPopupPosition(rawValue: lower) {
            return exact
        }
        switch lower {
        case "top_left", "topleft": return .topLeft
        case "top_right", "topright": return .topRight
        case "bottom_left", "bottomleft": return .bottomLeft
        case "bottom_right", "bottomright": return .bottomRight
        case "bottom_center", "bottomcenter": return .bottomCenter
        default: return nil
        }
    }

    private static func applyAppearanceFields(
        from table: [String: CompletionTOMLValue],
        into appearance: inout CompletionAppearance,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) {
        if let raw = table["material"] {
            if let str = raw.stringValue,
                let material = CompletionMaterial(rawValue: str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            {
                appearance.material = material
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'material' value"))
            }
        }
        if let raw = table["solid_tone"] ?? table["solidTone"] {
            if let str = raw.stringValue,
                let tone = CompletionSolidTone(rawValue: str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            {
                appearance.solidTone = tone
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'solid_tone' value"))
            }
        }
        if let raw = table["font_size"] ?? table["fontSize"] {
            if let val = raw.numericValue {
                appearance.fontSize = val
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'font_size' value"))
            }
        }
        if let raw = table["font_color_hex"] ?? table["font_color"] ?? table["fontColorHex"] {
            if let str = raw.stringValue {
                appearance.fontColorHex = str
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'font_color_hex' value"))
            }
        }
        if let raw = table["row_padding"] ?? table["rowPadding"] {
            if let val = raw.numericValue {
                appearance.rowPadding = val
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'row_padding' value"))
            }
        }
        if let raw = table["row_height"] ?? table["rowHeight"] {
            if let val = raw.numericValue {
                appearance.rowHeight = val
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'row_height' value"))
            }
        }
        if let raw = table["badge_palette"] ?? table["badgePalette"] {
            if let str = raw.stringValue,
                let palette = CompletionBadgePalette(
                    rawValue: str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            {
                appearance.badgePalette = palette
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'badge_palette' value"))
            }
        }
        if let raw = table["popup_width"] ?? table["popupWidth"] {
            if let val = raw.numericValue {
                appearance.popupWidth = val
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'popup_width' value"))
            }
        }
        if let raw = table["detail_width"] ?? table["detailWidth"] {
            if let val = raw.numericValue {
                appearance.detailWidth = val
            } else {
                warnings.append(warning(layer, input, "Invalid appearance 'detail_width' value"))
            }
        }
    }

    private static func parseAppSnippets(
        _ raw: CompletionTOMLValue,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> [String: [CompletionSnippetRecord]] {
        guard let dict = raw.tableValue else {
            warnings.append(warning(layer, input, "Expected table for 'app_snippets'"))
            return [:]
        }
        var result: [String: [CompletionSnippetRecord]] = [:]
        for (bundleID, value) in dict.sorted(by: { $0.key < $1.key }) {
            let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else {
                warnings.append(warning(layer, input, "Ignored empty bundle ID in 'app_snippets'"))
                continue
            }
            if let subTable = value.tableValue,
                subTable.values.contains(where: { inner in
                    guard let innerTable = inner.tableValue else { return false }
                    return innerTable["expand"] == nil && innerTable["url"] == nil
                        && innerTable.values.contains(where: { $0.tableValue != nil })
                })
            {
                warnings.append(
                    warning(
                        layer, input,
                        "Nested table '\(cleanID)' in 'app_snippets' looks like an unquoted bundle ID; "
                            + "quote it like [app_snippets.\"com.apple.Terminal\"]"))
                continue
            }
            let parsed = parseSnippets(
                value,
                source: .app,
                idPrefix: "config:app:\(cleanID.lowercased())",
                layer: layer,
                input: input,
                warnings: &warnings)
            if !parsed.isEmpty {
                let existingKey = result.keys.first {
                    $0.caseInsensitiveCompare(cleanID) == .orderedSame
                } ?? cleanID
                let existing = result[existingKey] ?? []
                result[existingKey] = mergeSnippets(base: existing, overlay: parsed)
            }
        }
        return result
    }

    private static func parseSnippets(
        _ raw: CompletionTOMLValue,
        source: CompletionSourceID,
        idPrefix: String,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> [CompletionSnippetRecord] {
        var records: [CompletionSnippetRecord] = []

        if let array = raw.arrayValue {
            for (index, entry) in array.enumerated() {
                guard let table = entry.tableValue else {
                    warnings.append(warning(layer, input, "Skipped non-table snippet at index \(index)"))
                    continue
                }
                if let record = buildSnippet(
                    from: table,
                    fallbackKey: nil,
                    source: source,
                    idPrefix: idPrefix,
                    layer: layer,
                    input: input,
                    warnings: &warnings)
                {
                    records.append(record)
                }
            }
            return records
        }

        if let dict = raw.tableValue {
            for (mapKey, entry) in dict.sorted(by: { $0.key < $1.key }) {
                if let str = entry.stringValue {
                    let record = CompletionSnippetRecord(
                        id: "\(idPrefix):\(normalizedKey(mapKey))",
                        key: mapKey,
                        label: mapKey,
                        expand: str,
                        source: source)
                    if let error = record.validate() {
                        warnings.append(
                            warning(layer, input, "Skipped invalid snippet '\(mapKey)': \(describeValidationError(error))"))
                    } else {
                        records.append(record)
                    }
                } else if let table = entry.tableValue {
                    if let record = buildSnippet(
                        from: table,
                        fallbackKey: mapKey,
                        source: source,
                        idPrefix: idPrefix,
                        layer: layer,
                        input: input,
                        warnings: &warnings)
                    {
                        records.append(record)
                    }
                } else {
                    warnings.append(warning(layer, input, "Skipped invalid snippet entry '\(mapKey)'"))
                }
            }
            return records
        }

        warnings.append(warning(layer, input, "Expected array or table for snippets"))
        return []
    }

    private static func buildSnippet(
        from table: [String: CompletionTOMLValue],
        fallbackKey: String?,
        source: CompletionSourceID,
        idPrefix: String,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> CompletionSnippetRecord? {
        let key = table["key"]?.stringValue ?? fallbackKey ?? ""
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = table["label"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel = (label?.isEmpty == false) ? (label ?? trimmedKey) : trimmedKey

        let hasExpand = table["expand"] != nil
        let hasExpansion = table["expansion"] != nil
        if hasExpand && hasExpansion {
            warnings.append(
                warning(layer, input, "Snippet '\(trimmedKey)' defines both 'expand' and 'expansion'; using 'expand'"))
        }
        let expandValue = table["expand"]?.stringValue ?? table["expansion"]?.stringValue
        let urlValue = table["url"]?.stringValue
        let description = table["description"]?.stringValue

        let record = CompletionSnippetRecord(
            id: "\(idPrefix):\(normalizedKey(trimmedKey))",
            key: trimmedKey,
            label: resolvedLabel,
            expand: expandValue,
            url: urlValue,
            description: description,
            source: source)

        if let error = record.validate() {
            warnings.append(
                warning(layer, input, "Skipped invalid snippet '\(trimmedKey)': \(describeValidationError(error))"))
            return nil
        }
        return record
    }

    private static func parseCustomProviders(
        _ raw: CompletionTOMLValue,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> [CompletionRawProviderConfig] {
        var result: [CompletionRawProviderConfig] = []

        if let array = raw.arrayValue {
            for (index, entry) in array.enumerated() {
                guard let table = entry.tableValue else {
                    warnings.append(warning(layer, input, "Skipped non-table custom_provider at index \(index)"))
                    continue
                }
                if let provider = buildCustomProvider(
                    from: table,
                    fallbackID: nil,
                    layer: layer,
                    input: input,
                    warnings: &warnings)
                {
                    result.append(provider)
                }
            }
            return result
        }

        if let dict = raw.tableValue {
            for (mapKey, entry) in dict.sorted(by: { $0.key < $1.key }) {
                guard let table = entry.tableValue else {
                    warnings.append(warning(layer, input, "Skipped non-table custom_provider '\(mapKey)'"))
                    continue
                }
                if let provider = buildCustomProvider(
                    from: table,
                    fallbackID: mapKey,
                    layer: layer,
                    input: input,
                    warnings: &warnings)
                {
                    result.append(provider)
                }
            }
            return result
        }

        warnings.append(warning(layer, input, "Expected array or table for 'custom_providers'"))
        return []
    }

    private static func buildCustomProvider(
        from table: [String: CompletionTOMLValue],
        fallbackID: String?,
        layer: CompletionConfigLayer,
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) -> CompletionRawProviderConfig? {
        let rawID = table["id"]?.stringValue ?? fallbackID ?? ""
        let trimmedID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            warnings.append(warning(layer, input, "Skipped custom_provider with missing 'id'"))
            return nil
        }
        return CompletionRawProviderConfig(
            id: trimmedID,
            label: table["label"]?.stringValue,
            command: table["command"]?.stringValue,
            mode: table["mode"]?.stringValue,
            ttl: table["ttl"]?.numericValue,
            debounce: table["debounce"]?.numericValue,
            scope: table["scope"]?.stringValue,
            badge: table["badge"]?.stringValue,
            description: table["description"]?.stringValue,
            emptyHint: table["empty_hint"]?.stringValue ?? table["emptyHint"]?.stringValue)
    }

    /// Merges snippet arrays by normalized key where `overlay` wins in place or appends in order.
    static func mergeSnippets(
        base: [CompletionSnippetRecord],
        overlay: [CompletionSnippetRecord]
    ) -> [CompletionSnippetRecord] {
        var result = base
        var indexByKey: [String: Int] = [:]
        for (index, item) in result.enumerated() {
            indexByKey[normalizedKey(item.key)] = index
        }
        for item in overlay {
            let key = normalizedKey(item.key)
            if let existingIndex = indexByKey[key] {
                result[existingIndex] = item
            } else {
                indexByKey[key] = result.count
                result.append(item)
            }
        }
        return result
    }

    private static func mergeRexHosts(
        _ raw: CompletionTOMLValue,
        into hosts: inout [RexHostMapping],
        input: CompletionConfigInput,
        warnings: inout [CompletionConfigWarning]
    ) {
        guard let entries = raw.arrayValue else {
            warnings.append(warning(input.layer, input, "Expected array for 'rex_hosts'"))
            return
        }
        if entries.isEmpty {
            hosts.removeAll()
            return
        }
        var indices = Dictionary(uniqueKeysWithValues: hosts.enumerated().map { ($0.element.server.lowercased(), $0.offset) })
        for (index, entry) in entries.enumerated() {
            guard let table = entry.tableValue,
                let server = table["server"]?.stringValue,
                let ssh = table["ssh"]?.stringValue,
                let mapping = CompletionRemoteProtocol.validatedRexHost(server: server, ssh: ssh)
            else {
                let message = "Ignored invalid rex_hosts[\(index)]: expected a server and direct SSH target"
                warnings.append(warning(input.layer, input, message))
                continue
            }
            let key = mapping.server.lowercased()
            if let previous = indices[key] {
                hosts[previous] = mapping
            } else {
                indices[key] = hosts.count
                hosts.append(mapping)
            }
        }
    }

    private static func mergeCustomProviders(
        base: [CompletionRawProviderConfig],
        overlay: [CompletionRawProviderConfig]
    ) -> [CompletionRawProviderConfig] {
        var result = base
        var indexByID: [String: Int] = [:]
        for (index, provider) in result.enumerated() {
            indexByID[normalizedKey(provider.id)] = index
        }
        for provider in overlay {
            let key = normalizedKey(provider.id)
            if let existingIndex = indexByID[key] {
                result[existingIndex] = provider
            } else {
                indexByID[key] = result.count
                result.append(provider)
            }
        }
        return result
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func warning(
        _ layer: CompletionConfigLayer,
        _ input: CompletionConfigInput,
        _ message: String
    ) -> CompletionConfigWarning {
        CompletionConfigWarning(layer: layer, filePath: input.filePath, message: message)
    }

    private static func describeValidationError(_ error: CompletionSnippetRecord.ValidationError) -> String {
        switch error {
        case .missingKey: "missing key"
        case .bothExpandAndURL: "cannot specify both expand and url"
        case .neitherExpandNorURL: "must specify either expand or url"
        case .emptyURL: "empty url"
        case .unsafeURLScheme(let scheme): "blocked URL scheme '\(scheme)'"
        }
    }
}
