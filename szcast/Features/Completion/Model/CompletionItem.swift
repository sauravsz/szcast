import CoreGraphics
import Foundation

/// Identifies a source provider for contextual completion items.
enum CompletionSourceID: Hashable, Codable, Sendable, Identifiable {
    case recent
    case files
    case app
    case manual
    case skills
    case git
    case branch
    case tag
    case remote
    case npm
    case make
    case docs
    case scripts
    case path
    case url
    case custom(String)

    static let builtInScopes: [CompletionSourceID] = [
        .files,
        .git,
        .branch,
        .tag,
        .remote,
        .npm,
        .make,
        .skills,
        .docs,
        .manual,
        .scripts,
        .app,
        .url,
        .path
    ]

    private static let allResolvableBuiltIns: [CompletionSourceID] = builtInScopes + [.recent]

    var id: String {
        switch self {
        case .recent: "recent"
        case .files: "files"
        case .app: "app"
        case .manual: "manual"
        case .skills: "skills"
        case .git: "git"
        case .branch: "branch"
        case .tag: "tag"
        case .remote: "remote"
        case .npm: "npm"
        case .make: "make"
        case .docs: "docs"
        case .scripts: "scripts"
        case .path: "path"
        case .url: "url"
        case .custom(let name): "custom:\(name.lowercased())"
        }
    }

    var scopeName: String {
        switch self {
        case .recent: "recent"
        case .files: "file"
        case .app: "app"
        case .manual: "user"
        case .skills: "skill"
        case .git: "git"
        case .branch: "branch"
        case .tag: "tag"
        case .remote: "remote"
        case .npm: "npm"
        case .make: "make"
        case .docs: "doc"
        case .scripts: "script"
        case .path: "path"
        case .url: "url"
        case .custom(let name): name.lowercased()
        }
    }

    var aliases: [String] {
        switch self {
        case .recent: ["rec", "history"]
        case .files: ["f", "files"]
        case .app: ["a", "apps"]
        case .manual: ["u", "snippet", "snippets", "manual"]
        case .skills: ["s", "sk", "skills"]
        case .git: ["g"]
        case .branch: ["b", "br", "branches"]
        case .tag: ["t", "tags"]
        case .remote: ["r", "rem", "remotes"]
        case .npm: ["n"]
        case .make: ["m", "makefile"]
        case .docs: ["d", "ai", "docs", "markdown", "md"]
        case .scripts: ["sc", "scripts", "run"]
        case .path: ["p", "paths"]
        case .url: ["l", "link", "links", "urls"]
        case .custom: []
        }
    }

    var title: String {
        switch self {
        case .recent: "Recent"
        case .files: "Files"
        case .app: "App Context"
        case .manual: "Snippets"
        case .skills: "Skills"
        case .git: "Git"
        case .branch: "Branches"
        case .tag: "Tags"
        case .remote: "Remotes"
        case .npm: "npm Scripts"
        case .make: "Make Targets"
        case .docs: "Docs"
        case .scripts: "Scripts"
        case .path: "Paths"
        case .url: "URLs"
        case .custom(let name): name
        }
    }

    var subtitle: String {
        switch self {
        case .recent: "Recently used completions"
        case .files: "Files in the active workspace"
        case .app: "Completions scoped to the frontmost app"
        case .manual: "User-defined snippets and expansions"
        case .skills: "Installed skills and commands"
        case .git: "Branches, tags, and remotes"
        case .branch: "Git branches in the active repo"
        case .tag: "Git tags in the active repo"
        case .remote: "Git remotes in the active repo"
        case .npm: "Scripts from package.json"
        case .make: "Targets from Makefile"
        case .docs: "Markdown and documentation headings"
        case .scripts: "Project scripts and tasks"
        case .path: "Live filesystem path completion"
        case .url: "Saved links and quick URLs"
        case .custom(let name): "Custom scope \(name)"
        }
    }

    var symbolName: String {
        switch self {
        case .recent: "clock"
        case .files: "doc"
        case .app: "app.dashed"
        case .manual: "text.insert"
        case .skills: "sparkles"
        case .git: "arrow.triangle.branch"
        case .branch: "arrow.triangle.branch"
        case .tag: "tag"
        case .remote: "network"
        case .npm: "shippingbox"
        case .make: "hammer"
        case .docs: "book"
        case .scripts: "terminal"
        case .path: "folder"
        case .url: "link"
        case .custom: "puzzlepiece.extension"
        }
    }

    var badgeLabel: String {
        switch self {
        case .recent: "REC"
        case .files: "FILE"
        case .app: "APP"
        case .manual: "TXT"
        case .skills: "SKL"
        case .git: "GIT"
        case .branch: "BR"
        case .tag: "TAG"
        case .remote: "REM"
        case .npm: "NPM"
        case .make: "MAKE"
        case .docs: "DOC"
        case .scripts: "RUN"
        case .path: "PATH"
        case .url: "URL"
        case .custom(let name): String(name.prefix(4)).uppercased()
        }
    }

    var browserCategory: CompletionCategory? {
        switch self {
        case .recent: .recent
        case .files, .path: .files
        case .app: .app
        case .manual, .url: .manual
        case .skills: .skills
        case .git, .branch, .tag, .remote: .git
        case .docs: .docs
        case .npm, .make, .scripts: .scripts
        case .custom: nil
        }
    }

    /// Resolves a scope token (with or without a leading `@`) into a source ID.
    static func resolveScope(
        _ raw: String,
        customScopes: [String: CompletionSourceID] = [:]
    ) -> CompletionSourceID? {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("@") {
            normalized.removeFirst()
        }
        let lower = normalized.lowercased()
        guard !lower.isEmpty else { return nil }

        for (key, value) in customScopes {
            var cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanKey.hasPrefix("@") {
                cleanKey.removeFirst()
            }
            if cleanKey.lowercased() == lower {
                return value
            }
        }

        return allResolvableBuiltIns.first {
            $0.scopeName.lowercased() == lower || $0.aliases.contains(lower)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw.hasPrefix("custom:") {
            let suffix = String(raw.dropFirst("custom:".count))
            self = .custom(suffix.lowercased())
            return
        }
        switch raw.lowercased() {
        case "recent": self = .recent
        case "files": self = .files
        case "app": self = .app
        case "manual": self = .manual
        case "skills": self = .skills
        case "git": self = .git
        case "branch": self = .branch
        case "tag": self = .tag
        case "remote": self = .remote
        case "npm": self = .npm
        case "make": self = .make
        case "docs": self = .docs
        case "scripts": self = .scripts
        case "path": self = .path
        case "url": self = .url
        default: self = .custom(raw.lowercased())
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}

/// Sidebar categories displayed in the empty-query completion browser.
enum CompletionCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case recent
    case files
    case app
    case manual
    case skills
    case git
    case docs
    case scripts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "Recent"
        case .files: "Files"
        case .app: "App"
        case .manual: "Manual"
        case .skills: "Skills"
        case .git: "Git"
        case .docs: "Docs"
        case .scripts: "Scripts"
        }
    }

    var symbolName: String {
        switch self {
        case .recent: "clock"
        case .files: "doc"
        case .app: "app.dashed"
        case .manual: "text.insert"
        case .skills: "sparkles"
        case .git: "arrow.triangle.branch"
        case .docs: "book"
        case .scripts: "terminal"
        }
    }

    var sourceIDs: [CompletionSourceID] {
        switch self {
        case .recent: [.recent]
        case .files: [.files, .path]
        case .app: [.app]
        case .manual: [.manual, .url]
        case .skills: [.skills]
        case .git: [.git, .branch, .tag, .remote]
        case .docs: [.docs]
        case .scripts: [.npm, .make, .scripts]
        }
    }
}

/// Semantic kind of a completion candidate.
enum CompletionKind: String, Codable, Sendable {
    case text
    case url
    case path
    case permission
    case scopePicker
    case cheatSheet
}

/// Pure data model representing a single completion result.
struct CompletionItem: Equatable, Sendable, Identifiable {
    let id: String
    let source: CompletionSourceID
    let kind: CompletionKind
    let key: String
    let label: String
    let expansion: String?
    let url: String?
    let description: String?
    let detail: String?
    let badge: String
    let cursorOffsetFromEnd: Int?
    let filePath: String?
    let isSensitive: Bool

    init(
        id: String,
        source: CompletionSourceID,
        kind: CompletionKind,
        key: String,
        label: String,
        expansion: String? = nil,
        url: String? = nil,
        description: String? = nil,
        detail: String? = nil,
        badge: String? = nil,
        cursorOffsetFromEnd: Int? = nil,
        filePath: String? = nil,
        isSensitive: Bool = false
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
        self.badge = badge ?? source.badgeLabel
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
        self.filePath = filePath
        self.isSensitive = isSensitive
    }

    var previewText: String {
        detail ?? expansion ?? url ?? description ?? ""
    }

    var insertionText: String {
        expansion ?? url ?? filePath ?? key
    }

    var isURL: Bool {
        kind == .url && url != nil
    }

    var isRecordableInLearning: Bool {
        source != .path
            && kind != .path
            && kind != .permission
            && kind != .scopePicker
            && kind != .cheatSheet
            && !isSensitive
    }

    static let cheatSheetItems: [CompletionItem] = {
        let scopes: [(String, String, String)] = [
            ("@file", "Filter workspace files", "Alias: @f, @files"),
            ("@git", "Filter git branches, tags, and remotes", "Alias: @g"),
            ("@branch", "Filter git branches", "Alias: @b, @br, @branches"),
            ("@tag", "Filter git tags", "Alias: @t, @tags"),
            ("@remote", "Filter git remotes", "Alias: @r, @rem, @remotes"),
            ("@npm", "Filter package.json scripts", "Alias: @n"),
            ("@make", "Filter Makefile targets", "Alias: @m, @makefile"),
            ("@skill", "Filter installed skills", "Alias: @s, @sk, @skills"),
            ("@doc", "Filter documentation headings", "Alias: @d, @ai, @docs, @md"),
            ("@user", "Filter manual snippets", "Alias: @u, @snippet, @manual"),
            ("@app", "Filter frontmost app completions", "Alias: @a, @apps"),
            ("@url", "Filter saved URLs", "Alias: @l, @link, @links, @urls"),
            ("~/", "Complete home-directory paths", "Live filesystem lookup"),
            ("/", "Complete absolute paths", "Live filesystem lookup"),
            ("./", "Complete paths relative to active folder", "Live filesystem lookup"),
            ("../", "Complete parent-directory paths", "Live filesystem lookup"),
            ("@@", "Search literal @ text without scope parsing", "Example: @@team")
        ]
        let shortcuts: [(String, String, String)] = [
            ("Tab / Return", "Insert the selected completion", "Replaces trigger and query"),
            ("Up / Down", "Move selection or scroll detail pane", "Arrows: ↑ / ↓"),
            ("Left / Right", "Switch browser sidebar and list panes", "Arrows: ← / →"),
            ("Space", "Toggle detail pane focus", "Inserts space in paths and scope prefix"),
            ("Ctrl+Space", "Toggle detail pane focus anywhere", "Works inside path completion"),
            ("Esc", "Leave detail pane or dismiss popup", "Restores focus to previous app"),
            ("Cmd+C", "Copy raw completion value", "Shortcut: ⌘C"),
            ("Cmd+S", "Save current value as a manual snippet", "Shortcut: ⌘S"),
            ("Cmd+O", "Open selected URL completion", "Shortcut: ⌘O"),
            ("Cmd+R", "Rescan workspace sources", "Shortcut: ⌘R")
        ]

        var items: [CompletionItem] = []
        items.reserveCapacity(scopes.count + shortcuts.count)
        for (syntax, desc, extra) in scopes {
            items.append(
                CompletionItem(
                    id: "cheatsheet:scope:\(syntax)",
                    source: .manual,
                    kind: .cheatSheet,
                    key: syntax,
                    label: syntax,
                    description: desc,
                    detail: "\(syntax) — \(desc)\n\(extra)",
                    badge: "HELP"
                ))
        }
        for (shortcut, desc, extra) in shortcuts {
            items.append(
                CompletionItem(
                    id: "cheatsheet:key:\(shortcut)",
                    source: .manual,
                    kind: .cheatSheet,
                    key: shortcut,
                    label: shortcut,
                    description: desc,
                    detail: "\(shortcut) — \(desc)\n\(extra)",
                    badge: "KEY"
                ))
        }
        return items
    }()

    /// Builds scope-picker rows filtered by prefix or substring across scope name, aliases, and title.
    static func scopePickerItems(
        filter: String,
        customScopes: [CompletionSourceID] = []
    ) -> [CompletionItem] {
        var cleaned = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("@") {
            cleaned.removeFirst()
        }
        let needle = cleaned.lowercased()

        var seen: Set<String> = []
        var candidates: [CompletionSourceID] = []
        for scope in CompletionSourceID.builtInScopes + customScopes where seen.insert(scope.id).inserted {
            candidates.append(scope)
        }

        let ordered: [CompletionSourceID]
        if needle.isEmpty {
            ordered = candidates
        } else {
            var prefixHits: [CompletionSourceID] = []
            var substringHits: [CompletionSourceID] = []
            for scope in candidates {
                let fields = [scope.scopeName.lowercased(), scope.title.lowercased()]
                    + scope.aliases.map { $0.lowercased() }
                if fields.contains(where: { $0.hasPrefix(needle) }) {
                    prefixHits.append(scope)
                } else if fields.contains(where: { $0.contains(needle) }) {
                    substringHits.append(scope)
                }
            }
            ordered = prefixHits + substringHits
        }

        return ordered.map { scope in
            let aliasSummary = scope.aliases.isEmpty
                ? ""
                : " (aliases: \(scope.aliases.map { "@\($0)" }.joined(separator: ", ")))"
            return CompletionItem(
                id: "scope:\(scope.id)",
                source: scope,
                kind: .scopePicker,
                key: "@\(scope.scopeName)",
                label: "@\(scope.scopeName)",
                expansion: "@\(scope.scopeName) ",
                description: scope.subtitle,
                detail: "\(scope.title)\(aliasSummary)\n\(scope.subtitle)",
                badge: scope.badgeLabel
            )
        }
    }

    /// Returns the five default starter snippets with dynamic values evaluated at call time.
    static func builtInStarterItems(
        now: Date = Date(),
        uuid: () -> String = { UUID().uuidString.lowercased() },
        clipboard: String? = nil
    ) -> [CompletionItem] {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateValue = dateFormatter.string(from: now)

        let nowFormatter = DateFormatter()
        nowFormatter.locale = Locale(identifier: "en_US_POSIX")
        nowFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let nowValue = nowFormatter.string(from: now)

        let uuidValue = uuid()
        let clipboardValue = clipboard ?? ""

        return [
            CompletionItem(
                id: "starter:date",
                source: .manual,
                kind: .text,
                key: "date",
                label: "date",
                expansion: dateValue,
                description: "Current date (YYYY-MM-DD)",
                badge: "TXT"
            ),
            CompletionItem(
                id: "starter:now",
                source: .manual,
                kind: .text,
                key: "now",
                label: "now",
                expansion: nowValue,
                description: "Current date and time",
                badge: "TXT"
            ),
            CompletionItem(
                id: "starter:uuid",
                source: .manual,
                kind: .text,
                key: "uuid",
                label: "uuid",
                expansion: uuidValue,
                description: "Random lowercase UUID",
                badge: "TXT"
            ),
            CompletionItem(
                id: "starter:paste",
                source: .manual,
                kind: .text,
                key: "paste",
                label: "paste",
                expansion: clipboardValue,
                description: "Current clipboard text",
                badge: "TXT"
            ),
            CompletionItem(
                id: "starter:shrug",
                source: .manual,
                kind: .text,
                key: "shrug",
                label: "shrug",
                expansion: #"¯\_(ツ)_/¯"#,
                description: "Shrug emoticon",
                badge: "TXT"
            )
        ]
    }
}

/// Screen anchor mode for the completion popup panel.
enum CompletionPopupPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case topLeft = "top-left"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomRight = "bottom-right"
    case center
    case bottomCenter = "bottom-center"

    var id: String { rawValue }

    /// Computes a popup frame clamped inside `visibleFrame` with a 14 pt edge margin.
    static func frameForPopup(
        size: CGSize,
        position: CompletionPopupPosition,
        visibleFrame: CGRect,
        caretRect: CGRect?
    ) -> CGRect {
        let margin: CGFloat = 14
        let caretGap: CGFloat = 6

        let maxWidth = max(0, visibleFrame.width - margin * 2)
        let maxHeight = max(0, visibleFrame.height - margin * 2)
        let safeWidth = size.width.isFinite ? max(0, size.width) : 0
        let safeHeight = size.height.isFinite ? max(0, size.height) : 0
        let width = visibleFrame.width >= margin * 2
            ? min(safeWidth, maxWidth)
            : min(safeWidth, max(0, visibleFrame.width))
        let height = visibleFrame.height >= margin * 2
            ? min(safeHeight, maxHeight)
            : min(safeHeight, max(0, visibleFrame.height))

        let padX = min(margin, max(0, (visibleFrame.width - width) / 2))
        let padY = min(margin, max(0, (visibleFrame.height - height) / 2))
        let minX = visibleFrame.minX + padX
        let maxX = visibleFrame.maxX - padX - width
        let minY = visibleFrame.minY + padY
        let maxY = visibleFrame.maxY - padY - height

        var originX: CGFloat
        var originY: CGFloat

        switch position {
        case .topLeft:
            originX = minX
            originY = maxY
        case .topRight:
            originX = maxX
            originY = maxY
        case .bottomLeft:
            originX = minX
            originY = minY
        case .bottomRight:
            originX = maxX
            originY = minY
        case .center:
            originX = visibleFrame.midX - width / 2
            originY = visibleFrame.midY - height / 2
        case .bottomCenter:
            originX = visibleFrame.midX - width / 2
            originY = minY
        case .auto:
            if let caret = caretRect,
                caret.height > 0,
                caret.origin.x.isFinite,
                caret.origin.y.isFinite
            {
                let belowY = caret.minY - caretGap - height
                let aboveY = caret.maxY + caretGap
                if belowY >= minY {
                    originY = belowY
                } else if aboveY + height <= visibleFrame.maxY - padY {
                    originY = aboveY
                } else {
                    let roomBelow = caret.minY - visibleFrame.minY
                    let roomAbove = visibleFrame.maxY - caret.maxY
                    originY = roomBelow >= roomAbove ? belowY : aboveY
                }
                originX = caret.minX
            } else {
                originX = visibleFrame.midX - width / 2
                originY = visibleFrame.midY - height / 2
            }
        }

        let clampedX = min(max(originX, minX), max(minX, maxX))
        let clampedY = min(max(originY, minY), max(minY, maxY))
        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }
}

enum CompletionMaterial: String, CaseIterable, Codable, Sendable {
    case glass
    case solid
}

enum CompletionSolidTone: String, CaseIterable, Codable, Sendable {
    case dark
    case light
}

enum CompletionBadgePalette: String, CaseIterable, Codable, Sendable {
    case minimal
    case pastel
    case saturated
}

/// Persisted visual configuration for the completion popup and detail pane.
struct CompletionAppearance: Equatable, Codable, Sendable {
    static let fontSizeRange: ClosedRange<Double> = 10...20
    static let rowPaddingRange: ClosedRange<Double> = 0...20
    static let rowHeightRange: ClosedRange<Double> = 24...40
    static let popupWidthRange: ClosedRange<Double> = 300...600
    static let detailWidthRange: ClosedRange<Double> = 180...400

    var material: CompletionMaterial
    var solidTone: CompletionSolidTone
    var fontSize: Double
    var fontColorHex: String?
    var rowPadding: Double
    var rowHeight: Double
    var badgePalette: CompletionBadgePalette
    var popupWidth: Double
    var detailWidth: Double

    init(
        material: CompletionMaterial = .glass,
        solidTone: CompletionSolidTone = .dark,
        fontSize: Double = 13,
        fontColorHex: String? = nil,
        rowPadding: Double = 6,
        rowHeight: Double = 30,
        badgePalette: CompletionBadgePalette = .minimal,
        popupWidth: Double = 460,
        detailWidth: Double = 260
    ) {
        self.material = material
        self.solidTone = solidTone
        self.fontSize = fontSize
        self.fontColorHex = fontColorHex
        self.rowPadding = rowPadding
        self.rowHeight = rowHeight
        self.badgePalette = badgePalette
        self.popupWidth = popupWidth
        self.detailWidth = detailWidth
    }

    /// Clamps numeric fields into supported bounds and emits warnings for adjusted values.
    func clamped() -> (value: CompletionAppearance, warnings: [String]) {
        var warnings: [String] = []
        var result = self

        result.fontSize = Self.clampField(
            name: "fontSize", value: fontSize, fallback: 13, range: Self.fontSizeRange,
            warnings: &warnings)
        result.rowPadding = Self.clampField(
            name: "rowPadding", value: rowPadding, fallback: 6, range: Self.rowPaddingRange,
            warnings: &warnings)
        result.rowHeight = Self.clampField(
            name: "rowHeight", value: rowHeight, fallback: 30, range: Self.rowHeightRange,
            warnings: &warnings)
        result.popupWidth = Self.clampField(
            name: "popupWidth", value: popupWidth, fallback: 460, range: Self.popupWidthRange,
            warnings: &warnings)
        result.detailWidth = Self.clampField(
            name: "detailWidth", value: detailWidth, fallback: 260, range: Self.detailWidthRange,
            warnings: &warnings)

        let trimmedHex = fontColorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = trimmedHex, !hex.isEmpty {
            if material == .glass {
                warnings.append("fontColorHex is ignored when material is glass")
                result.fontColorHex = nil
            } else {
                result.fontColorHex = hex
            }
        } else {
            result.fontColorHex = nil
        }

        return (result, warnings)
    }

    private static func clampField(
        name: String,
        value: Double,
        fallback: Double,
        range: ClosedRange<Double>,
        warnings: inout [String]
    ) -> Double {
        guard value.isFinite else {
            warnings.append("\(name) was non-finite; reset to \(fallback)")
            return fallback
        }
        if value < range.lowerBound {
            warnings.append("\(name) \(value) clamped to minimum \(range.lowerBound)")
            return range.lowerBound
        }
        if value > range.upperBound {
            warnings.append("\(name) \(value) clamped to maximum \(range.upperBound)")
            return range.upperBound
        }
        return value
    }
}
