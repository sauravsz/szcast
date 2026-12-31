import AppKit
import CryptoKit
import SwiftUI

struct ClipboardList: View {

    @Environment(\.metrics) private var metrics
    let results: [ClipboardItem]
    let selectedID: ClipboardItem.ID?
    /// Changes only when the list should scroll, so mouse selection never yanks it.
    let scroll: ScrollIntent
    let onSelect: (ClipboardItem) -> Void
    let onActivate: () -> Void
    let onActions: (ClipboardItem) -> Void
    /// Nil when the entry has nothing left to hand over, which is reported rather than dragged.
    let onDragPayload: (ClipboardItem) -> ClipDragPayload?
    let onDropped: () -> Void
    @Environment(ClipboardStore.self) private var store

    private enum Row: Identifiable {
        case header(String)
        case item(ClipboardItem, slot: Character?)
        var id: String {
            switch self {
            case .header(let title): return "header-" + title
            case .item(let item, _): return item.id.uuidString
            }
        }
    }

    /// Whether the selection sits on flat index 0, whose section header should stay visible.
    private var firstRowSelected: Bool {
        selectedID != nil && selectedID == results.first?.id
    }

    /// Pins share one header; the rest are newest-first, a header per date bucket.
    private var rows: [Row] {
        var rows: [Row] = []
        var currentTitle: String?
        var pinnedSlot = 0
        for item in results {
            let title = item.isPinned ? String(localized: "Pinned") : DateBucket(for: item.createdAt).title
            if title != currentTitle {
                rows.append(.header(title))
                currentTitle = title
            }
            let slot = item.isPinned ? FavoriteSlots.digit(at: pinnedSlot) : nil
            if item.isPinned { pinnedSlot += 1 }
            rows.append(.item(item, slot: slot))
        }
        return rows
    }

    var body: some View {
        let rows = rows
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .header(let title):
                            SectionHeader(title: title, isFirst: row.id == rows.first?.id)
                        case .item(let item, let slot):
                            ClipboardRow(
                                item: item, selected: item.id == selectedID,
                                imageURL: store.imageURL(for: item),
                                ownsImage: store.ownsImage(of: item), slot: slot
                            )
                            .selectionFrame(item.id == selectedID)
                            .contentShape(Rectangle())
                            // The light catcher: `.contextMenu` stalls.
                            .onRightClick { onActions(item) }
                            .onRowClick(
                                select: { onSelect(item) },
                                activate: {
                                    onSelect(item)
                                    onActivate()
                                },
                                drag: RowDrag(
                                    item: { onDragPayload(item)?.dragItem }, dropped: onDropped)
                            )
                        }
                    }
                }
                .padding(.horizontal, metrics.spacing.md)
                .padding(.top, metrics.spacing.xs)
                .padding(.bottom, metrics.spacing.md)
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            // Snap to the origin on the first row so its section header shows too.
            .scrollFollowsSelection(
                scroll, row: selectedID?.uuidString, atOrigin: firstRowSelected, proxy: proxy)
        }
    }
}

enum DateBucket: Int {
    case today, yesterday, thisWeek, thisMonth, earlier

    var title: String {
        switch self {
        case .today: return String(localized: "Today")
        case .yesterday: return String(localized: "Yesterday")
        case .thisWeek: return String(localized: "This Week")
        case .thisMonth: return String(localized: "This Month")
        case .earlier: return String(localized: "Earlier")
        }
    }

    init(for date: Date, now: Date = Date(), calendar: Calendar = .current) {
        if calendar.isDateInToday(date) {
            self = .today
        } else if calendar.isDateInYesterday(date) {
            self = .yesterday
        } else if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            self = .thisWeek
        } else if calendar.isDate(date, equalTo: now, toGranularity: .month) {
            self = .thisMonth
        } else {
            self = .earlier
        }
    }
}

private struct ClipboardRow: View {

    @Environment(\.metrics) private var metrics
    let item: ClipboardItem
    let selected: Bool
    let imageURL: URL?
    let ownsImage: Bool
    /// This row's ⌘-digit, or nil when it is not among the first ten visible pins.
    let slot: Character?
    @Environment(PaletteState.self) private var palette
    @State private var hovered = false

    /// Selection wins over hover when a row is both; otherwise hover shows its fainter layer.
    private var fill: Color {
        if selected { return Theme.Colors.selection }
        if hovered { return Theme.Colors.rowHover }
        return .clear
    }

    var body: some View {
        IconCache.observeStyle()
        return HStack(spacing: metrics.spacing.lg) {
            thumbnail(item.colorValue)
                .frame(width: metrics.size.resultRowIcon, height: metrics.size.resultRowIcon)
            Text(previewText)
                .font(metrics.typography.menuRow)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            SlotChordReveal(slot: slot)
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(fill)
        )
        .armedHover($hovered)
    }

    private var previewText: String {
        switch item.kind {
        // Cap before trimming: never walk a multi-MB clipboard string per row.
        case .text:
            return String((item.text ?? "").prefix(200)).trimmingCharacters(
                in: .whitespacesAndNewlines)
        case .image: return String(localized: "Image")
        case .file:
            return item.filePath.map {
                URL(filePath: $0, directoryHint: .inferFromPath).lastPathComponent
            } ?? String(localized: "File")
        }
    }

    @ViewBuilder
    private func thumbnail(_ color: ColorValue?) -> some View {
        switch item.kind {
        case .text:
            // A colour states itself, so it takes the tile a glyph would otherwise fill.
            if let color {
                ColorSwatch(color: color)
                    .frame(width: artworkSize, height: artworkSize)
            } else if item.textForm == .link {
                Image(nsImage: IconCache.symbolIcon(named: "link")).resizable()
            } else if item.textForm == .email {
                Image(nsImage: IconCache.symbolIcon(named: "at")).resizable()
            } else {
                Image(nsImage: IconCache.symbolIcon(named: "doc.text")).resizable()
            }
        case .image:
            AsyncThumbnail(url: imageURL, maxPixel: 64, source: .image(derived: ownsImage)) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: artworkSize, height: artworkSize)
                    .clipShape(
                        RoundedRectangle(cornerRadius: metrics.radius.thumbnail, style: .continuous))
            } placeholder: {
                Image(nsImage: IconCache.symbolIcon(named: "photo")).resizable()
            }
        case .file:
            AsyncThumbnail(url: fileURL, maxPixel: 64, source: .file) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: artworkSize, height: artworkSize)
                    .clipShape(
                        RoundedRectangle(cornerRadius: metrics.radius.thumbnail, style: .continuous))
            } placeholder: {
                Image(nsImage: IconCache.symbolIcon(named: fileKind.systemImage)).resizable()
            }
        }
    }

    // Not `fileURLWithPath:`, which stats the path: on a network mount that stalls the render.
    private var fileURL: URL? {
        item.filePath.map { URL(filePath: $0, directoryHint: .inferFromPath) }
    }

    private var fileKind: ClipboardFileKind {
        item.filePath.map { ClipboardFileKind.of(path: $0) } ?? .other
    }

    private var artworkSize: CGFloat { metrics.size.resultRowIcon * IconCache.appIconExtent }
}

/// ImageIO for a blob we hold; QuickLook for a referenced file, which may be any type.
private enum ThumbnailSource {
    /// `derived` only for a blob we hold, so no copy is ever written beside someone else's file.
    case image(derived: Bool)
    case file

    func cached(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        switch self {
        case .image: return ImageThumbnail.cached(url, maxPixel: maxPixel)
        case .file: return FilePreviewThumbnail.cached(url, maxPixel: maxPixel)
        }
    }

    func loadAsync(_ url: URL, maxPixel: CGFloat) async -> NSImage? {
        switch self {
        case .image(let derived):
            return await ImageThumbnail.loadAsync(
                url, maxPixel: maxPixel, copyingWith: derived ? ClipboardTextWorker.executable : nil)
        case .file: return await FilePreviewThumbnail.loadAsync(url, maxPixel: maxPixel)
        }
    }
}

/// A downsampled thumbnail, decoding misses off the main thread.
private struct AsyncThumbnail<Content: View, Placeholder: View>: View {
    let url: URL?
    let maxPixel: CGFloat
    /// Not nested here: the off-main decode would carry this view's isolated `View` conformances.
    var source: ThumbnailSource = .image(derived: false)
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                content(Image(nsImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let hit = source.cached(url, maxPixel: maxPixel) {
                image = hit
                return
            }
            image = nil  // show the placeholder while a new image decodes
            image = await source.loadAsync(url, maxPixel: maxPixel)
        }
    }
}

struct ClipboardPreview: View {

    @Environment(\.metrics) private var metrics
    let item: ClipboardItem?
    @Environment(ClipboardStore.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if let item {
            VStack(alignment: .leading, spacing: 0) {
                content(for: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                ClipboardInfoSection(item: item, imageURL: store.imageURL(for: item))
            }
            .padding(.horizontal, metrics.spacing.xl)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func content(for item: ClipboardItem) -> some View {
        switch item.kind {
        case .text:
            if let color = item.colorValue {
                ColorPreview(color: color, text: item.text ?? "")
            } else if settings.clipboardFetchLinkPreviews, let webURL = item.websiteURL {
                ClipboardLinkPreviewView(url: webURL, rawText: item.text ?? "")
            } else {
                ClipboardCodePreview(text: item.text ?? "")
            }
        case .image:
            AsyncThumbnail(
                url: store.imageURL(for: item), maxPixel: metrics.size.clipboardPreviewPixel,
                source: .image(derived: store.ownsImage(of: item))
            ) { image in
                image
                    .resizable()
                    .scaledToFit()
                    .clipShape(
                        RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous)
                            .strokeBorder(Theme.Colors.cardStroke, lineWidth: 1)
                    )
            } placeholder: {
                Image(systemName: "photo").font(.system(.largeTitle))
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.tertiary)
            }
        case .file:
            if let path = item.filePath { FilePreviewStage(path: path) }
        }
    }
}

/// The "Information" block; disk-touching details are gathered off the main actor.
private struct ClipboardInfoSection: View {
    @Environment(\.metrics) private var metrics
    let item: ClipboardItem
    let imageURL: URL?

    @State private var details = Details()

    private struct Details: Equatable, Sendable {
        var characters: Int?
        var words: Int?
        var pixelSize: CGSize?
        var fileBytes: Int?
        var typeName: String?
    }

    private struct InfoRow: Identifiable {
        let label: String
        let value: String
        var icon: NSImage?
        var id: String { label }
    }

    /// Relative day plus exact time; shared, `DateFormatter` being expensive to build.
    @MainActor private static let copiedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            Text("Information")
                .font(metrics.typography.sectionHeader)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                let rows = self.rows
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider() }
                    HStack(spacing: metrics.spacing.sm) {
                        Text(row.label).foregroundStyle(.secondary)
                        Spacer(minLength: metrics.spacing.lg)
                        if let icon = row.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: metrics.scaled(20), height: metrics.scaled(20))
                        }
                        Text(row.value).lineLimit(1).truncationMode(.middle)
                    }
                    .font(metrics.typography.rowTrailing)
                    .padding(.vertical, metrics.spacing.sm)
                }
            }
        }
        .padding(.top, metrics.spacing.md)
        .padding(.bottom, metrics.spacing.md)
        .task(id: item.id) { await loadDetails() }
    }

    private var rows: [InfoRow] {
        var rows: [InfoRow] = []
        if let source {
            rows.append(InfoRow(label: String(localized: "Source"), value: source.name, icon: source.icon))
        }
        switch item.kind {
        case .text:
            let textForm = item.textForm ?? .plain
            let typeLabel: String =
                switch textForm {
                case .color: String(localized: "Color")
                case .link: String(localized: "Link")
                case .email: String(localized: "Email")
                case .plain: String(localized: "Text")
                }
            rows.append(InfoRow(label: String(localized: "Type"), value: typeLabel))
            if textForm == .link, let host = item.websiteURL?.host {
                rows.append(InfoRow(label: String(localized: "Host"), value: host))
            }
            // A colour's own notations are the pane above; its length is not what you came for.
            if textForm != .color {
                if let characters = details.characters {
                    rows.append(
                        InfoRow(label: String(localized: "Characters"), value: characters.formatted()))
                }
                if let words = details.words {
                    rows.append(InfoRow(label: String(localized: "Words"), value: words.formatted()))
                }
            }
        case .image:
            rows.append(InfoRow(label: String(localized: "Type"), value: String(localized: "Image")))
            if let size = details.pixelSize {
                rows.append(
                    InfoRow(
                        label: String(localized: "Dimensions"),
                        value: "\(Int(size.width))×\(Int(size.height))"))
            }
            if let bytes = details.fileBytes {
                rows.append(
                    InfoRow(
                        label: String(localized: "Size"),
                        value: Int64(bytes).formatted(.byteCount(style: .file))))
            }
        case .file:
            let path = item.filePath ?? ""
            rows.append(
                InfoRow(
                    label: String(localized: "Type"),
                    value: details.typeName ?? ClipboardFileKind.of(path: path).title))
            rows.append(
                InfoRow(
                    label: String(localized: "Path"),
                    value: (path as NSString).abbreviatingWithTildeInPath))
            if let bytes = details.fileBytes {
                rows.append(
                    InfoRow(
                        label: String(localized: "Size"),
                        value: Int64(bytes).formatted(.byteCount(style: .file))))
            }
        }
        rows.append(
            InfoRow(
                label: String(localized: "Copied"),
                value: Self.copiedFormatter.string(from: item.createdAt)))
        return rows
    }

    private var source: (name: String, icon: NSImage)? {
        IconCache.observeStyle()
        guard let bundleID = item.sourceBundleID,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return (url.deletingPathExtension().lastPathComponent, IconCache.icon(forFile: url.path))
    }

    private func loadDetails() async {
        // Only a text entry: a file's `text` is its path, and counting its words says nothing.
        let text = item.kind == .text ? item.text : nil
        let url = imageURL
        let filePath = item.filePath
        details = await Task.detached(priority: .userInitiated) {
            var details = Details()
            if let text {
                details.characters = text.count
                details.words = Self.wordCount(text)
            }
            if let url {
                details.pixelSize = ImageThumbnail.pixelSize(of: url)
                details.fileBytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            }
            if let filePath {
                let fileURL = URL(fileURLWithPath: filePath)
                let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
                details.fileBytes = values?.fileSize
                details.typeName = values?.contentType?.localizedDescription
            }
            return details
        }.value
    }

    /// Single pass: `split(whereSeparator:)` allocates per word, which a multi-MB copy feels.
    private nonisolated static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let separator = CharacterSet.whitespacesAndNewlines.contains(scalar)
            if !separator && !inWord { count += 1 }
            inWord = !separator
        }
        return count
    }
}

/// Rich developer preview with syntax highlighting and line numbers for code/text snippets.
private struct ClipboardCodePreview: View {
    let text: String
    @Environment(\.metrics) private var metrics
    @State private var cachedLines: [String] = []
    @State private var cachedLanguage: ClipboardSyntaxHighlighter.Language = .plain

    var body: some View {
        let lines = cachedLines.isEmpty && !text.isEmpty ? text.components(separatedBy: "\n") : cachedLines
        let language = cachedLanguage
        let isCode = language != .plain
        let gutterWidth = max(
            metrics.scaled(18),
            CGFloat(String(min(lines.count, 400)).count) * metrics.scaled(8)
        )
        return VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            if isCode {
                HStack {
                    Text(language.displayName)
                        .font(.system(size: metrics.scaled(10), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.Colors.accent)
                        .padding(.horizontal, metrics.spacing.sm)
                        .padding(.vertical, metrics.spacing.xxs)
                        .background(Theme.Colors.accent.opacity(0.12), in: Capsule())
                    Spacer()
                    Text("\(lines.count) lines")
                        .font(metrics.typography.compactKeyCap)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .padding(.horizontal, metrics.spacing.xs)
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: isCode ? metrics.spacing.xxs : metrics.spacing.sm) {
                    ForEach(Array(lines.prefix(400).enumerated()), id: \.offset) { index, line in
                        if isCode {
                            HStack(alignment: .top, spacing: metrics.spacing.lg) {
                                Text("\(index + 1)")
                                    .font(.system(size: metrics.scaled(11), design: .monospaced))
                                    .foregroundStyle(Theme.Colors.textTertiary)
                                    .frame(width: gutterWidth, alignment: .trailing)
                                Text(ClipboardSyntaxHighlighter.highlight(line, language: language))
                                    .font(metrics.typography.code)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(verbatim: line)
                                .font(metrics.typography.rowTitle)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if lines.count > 400 {
                        Text("\(lines.count - 400) more lines…")
                            .font(.caption2)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.vertical, 4)
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: text, initial: true) { _, newText in
            let split = newText.components(separatedBy: "\n")
            cachedLines = split
            cachedLanguage = ClipboardSyntaxHighlighter.detectLanguage(newText, lines: split)
        }
    }
}

private enum ClipboardSyntaxHighlighter {
    enum Language: String {
        case json = "JSON"
        case swift = "Swift"
        case javascript = "JavaScript"
        case python = "Python"
        case sql = "SQL"
        case shell = "Shell"
        case html = "HTML"
        case plain = "Text"

        var displayName: String {
            switch self {
            case .plain: return String(localized: "Text")
            default: return rawValue
            }
        }
    }

    private static let commentRegex = try? NSRegularExpression(pattern: "(//.*|#.*|--.*)", options: [])
    private static let stringRegex = try? NSRegularExpression(pattern: "\"(\\\\.|[^\"])*\"|'(\\\\.|[^'])*'", options: [])
    private static let numberRegex = try? NSRegularExpression(
        pattern: "\\b(\\d+(\\.\\d+)?|true|false|nil|null|None)\\b", options: [])
    private static let keywordRegex = try? NSRegularExpression(
        pattern:
            "\\b(func|let|var|const|def|class|struct|enum|import|from|return|if|else|switch|case|"
            + "default|while|for|in|try|catch|async|await|select|where|insert|delete|update|"
            + "table|public|private|static|override)\\b",
        options: [.caseInsensitive]
    )

    static func detectLanguage(_ text: String, lines: [String]? = nil) -> Language {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil {
                return .json
            }
        }
        if trimmed.hasPrefix("---\n") {
            return .plain
        }
        let firstLines = (lines ?? trimmed.components(separatedBy: "\n"))
            .prefix(20)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if firstLines.contains("import Foundation") || firstLines.contains("import SwiftUI")
            || firstLines.contains("import AppKit") || firstLines.contains("@MainActor")
            || firstLines.contains("@Observable")
            || (firstLines.contains("func ") && firstLines.contains("{"))
            || (firstLines.contains("struct ") && firstLines.contains("{"))
        {
            return .swift
        }
        if firstLines.contains("const ") && (firstLines.contains("=>") || firstLines.contains("= "))
            || firstLines.contains("function ") && firstLines.contains("{")
            || firstLines.contains("export default ")
        {
            return .javascript
        }
        if (firstLines.contains("def ") && firstLines.contains(":"))
            || (firstLines.contains("from ") && firstLines.contains(" import "))
        {
            return .python
        }
        let lower = firstLines.lowercased()
        if lower.hasPrefix("select ") && lower.contains(" from ") {
            return .sql
        }
        if trimmed.hasPrefix("#!/") {
            return .shell
        }
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") && trimmed.contains("</") {
            return .html
        }
        return .plain
    }

    static func highlight(_ line: String, language: Language) -> AttributedString {
        var attributed = AttributedString(line)
        guard language != .plain else { return attributed }

        let lineNSString = line as NSString
        let fullRange = NSRange(location: 0, length: lineNSString.length)
        var painted: [NSRange] = []
        // Advance past each winning comment or string so a `//` inside quotes cannot hide a trailing comment.
        var cursor = 0
        while cursor < fullRange.length {
            let tail = NSRange(location: cursor, length: fullRange.length - cursor)
            let nextComment = commentRegex?.firstMatch(in: line, range: tail)
            let nextString = stringRegex?.firstMatch(in: line, range: tail)
            let pick: (NSRange, Color)? = switch (nextComment, nextString) {
            case let (c?, s?):
                c.range.location <= s.range.location
                    ? (c.range, Theme.Colors.Syntax.comment)
                    : (s.range, Theme.Colors.Syntax.string)
            case let (c?, nil): (c.range, Theme.Colors.Syntax.comment)
            case let (nil, s?): (s.range, Theme.Colors.Syntax.string)
            case (nil, nil): nil
            }
            guard let (range, color) = pick, range.length > 0 else { break }
            if let r = Range(range, in: line), let attrRange = Range(r, in: attributed) {
                attributed[attrRange].foregroundColor = color
                painted.append(range)
            }
            cursor = NSMaxRange(range)
        }
        let trailing: [(NSRange, Color)] = [
            (numberRegex, Theme.Colors.Syntax.number),
            (keywordRegex, Theme.Colors.Syntax.keyword),
        ].flatMap { pair in
            pair.0?.matches(in: line, range: fullRange).map { ($0.range, pair.1) } ?? []
        }

        for (range, color) in trailing {
            if painted.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                continue
            }
            if let r = Range(range, in: line), let attrRange = Range(r, in: attributed) {
                attributed[attrRange].foregroundColor = color
                painted.append(range)
            }
        }

        return attributed
    }
}

@MainActor
@Observable
final class ClipboardLinkPreviewCache {
    static let shared = ClipboardLinkPreviewCache()

    struct Entry: Sendable {
        let metadata: ClipboardLinkMetadata
        let image: NSImage?
        let favicon: NSImage?
    }

    private final class EntryBox {
        let entry: Entry
        init(_ entry: Entry) { self.entry = entry }
    }

    private let cache: NSCache<NSURL, EntryBox> = {
        let cache = NSCache<NSURL, EntryBox>()
        cache.countLimit = 80
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private var inFlight: [URL: Task<Entry?, Never>] = [:]

    private init() {}

    func cached(for url: URL) -> Entry? {
        cache.object(forKey: url as NSURL)?.entry
    }

    func clearMemory() {
        cache.removeAllObjects()
    }

    func prefetch(url: URL) {
        guard cache.object(forKey: url as NSURL) == nil, inFlight[url] == nil else { return }
        _ = startFetch(for: url)
    }

    func load(url: URL) async -> Entry? {
        if let hit = cache.object(forKey: url as NSURL)?.entry { return hit }
        if let existing = inFlight[url] { return await existing.value }
        let task = startFetch(for: url)
        return await task.value
    }

    private func startFetch(for url: URL) -> Task<Entry?, Never> {
        let task = Task<Entry?, Never> { [weak self] in
            let fetched = await Self.fetchAndCache(url: url)
            await MainActor.run {
                guard let self else { return }
                self.inFlight[url] = nil
                if let fetched {
                    self.storeInMemory(fetched, for: url)
                }
            }
            return fetched
        }
        inFlight[url] = task
        return task
    }

    private func storeInMemory(_ entry: Entry, for url: URL) {
        let cost = Self.imageCost(entry.image) + Self.imageCost(entry.favicon) + 1_024
        cache.setObject(EntryBox(entry), forKey: url as NSURL, cost: cost)
    }

    private static func imageCost(_ image: NSImage?) -> Int {
        guard let image else { return 0 }
        let repBytes = image.representations.reduce(0) { sum, rep in
            if let bitmap = rep as? NSBitmapImageRep {
                return sum + max(0, bitmap.bytesPerRow * bitmap.pixelsHigh)
            }
            return sum
        }
        if repBytes > 0 { return repBytes }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }

    private nonisolated static var cacheDirectory: URL {
        AppPaths.caches().appending(path: "ClipboardLinkPreviews", directoryHint: .isDirectory)
    }

    private nonisolated static func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static let maxDiskEntries = 150
    private nonisolated static let maxDiskBytes: Int64 = 64 * 1024 * 1024
    private nonisolated static let maxHTMLBytes = 262_144
    private nonisolated static let maxImageBytes = 4 * 1024 * 1024
    private nonisolated static let requestTimeout: TimeInterval = 6.0
    private nonisolated static let resourceTimeout: TimeInterval = 8.0
    private nonisolated static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15"

    private nonisolated static func fetchAndCache(url: URL) async -> Entry? {
        guard EphemeralHTTP.isPublicHTTPURL(url) else { return nil }
        let key = cacheKey(for: url)
        let dir = cacheDirectory
        let metaURL = dir.appending(path: "\(key).json")
        let imageFileURL = dir.appending(path: "\(key).img")
        let faviconFileURL = dir.appending(path: "\(key).fav")

        if let data = try? Data(contentsOf: metaURL),
           let meta = try? JSONDecoder().decode(ClipboardLinkMetadata.self, from: data) {
            if let modified = (try? metaURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               Date().timeIntervalSince(modified) > 3_600
            {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: metaURL.path)
            }
            let hero = (try? Data(contentsOf: imageFileURL)).flatMap { NSImage(data: $0) }
            let fav = (try? Data(contentsOf: faviconFileURL)).flatMap { NSImage(data: $0) }
            return Entry(metadata: meta, image: hero, favicon: fav)
        }

        guard let html = await fetchHTMLPrefix(url: url, maxBytes: maxHTMLBytes) else {
            return nil
        }

        let metadata = ClipboardLinkMetadata.parse(html: html, baseURL: url)
        let hasUsefulContent = metadata.title != nil || metadata.summary != nil || metadata.imageURL != nil
        guard hasUsefulContent else { return nil }

        async let heroDataTask: Data? = {
            guard let imageURL = metadata.imageURL else { return nil }
            return await fetchImageData(url: imageURL)
        }()
        async let favDataTask = fetchFaviconData(for: metadata.faviconURL, host: url.host)
        let heroData = await heroDataTask
        let favData = await favDataTask

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(metadata) {
            try? encoded.write(to: metaURL, options: .atomic)
        }
        if let heroData { try? heroData.write(to: imageFileURL, options: .atomic) }
        if let favData { try? favData.write(to: faviconFileURL, options: .atomic) }
        pruneDiskCache(in: dir)

        return Entry(
            metadata: metadata,
            image: heroData.flatMap { NSImage(data: $0) },
            favicon: favData.flatMap { NSImage(data: $0) }
        )
    }

    private nonisolated static func pruneDiskCache(in dir: URL) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }
        var metaStems = Set<String>()
        var metas: [(url: URL, stem: String, modified: Date, bytes: Int64)] = []
        var companions: [String: [(url: URL, bytes: Int64)]] = [:]
        for file in files {
            let ext = file.pathExtension
            let stem = file.deletingPathExtension().lastPathComponent
            let vals = try? file.resourceValues(forKeys: Set(keys))
            let size = Int64(vals?.fileSize ?? 0)
            if ext == "json" {
                metaStems.insert(stem)
                metas.append((file, stem, vals?.contentModificationDate ?? .distantPast, size))
            } else if ext == "img" || ext == "fav" {
                companions[stem, default: []].append((file, size))
            }
        }
        for (stem, items) in companions where !metaStems.contains(stem) {
            for item in items { try? fm.removeItem(at: item.url) }
            companions.removeValue(forKey: stem)
        }
        var totalBytes = metas.reduce(Int64(0)) { sum, meta in
            sum + meta.bytes + (companions[meta.stem]?.reduce(0) { $0 + $1.bytes } ?? 0)
        }
        guard metas.count > maxDiskEntries || totalBytes > maxDiskBytes else { return }
        metas.sort { $0.modified < $1.modified }
        var remaining = metas.count
        for meta in metas {
            guard remaining > maxDiskEntries || totalBytes > maxDiskBytes else { break }
            try? fm.removeItem(at: meta.url)
            totalBytes -= meta.bytes
            for item in companions[meta.stem] ?? [] {
                try? fm.removeItem(at: item.url)
                totalBytes -= item.bytes
            }
            remaining -= 1
        }
    }

    private nonisolated static func fetchHTMLPrefix(
        url: URL,
        maxBytes: Int
    ) async -> String? {
        guard maxBytes > 0, EphemeralHTTP.isPublicHTTPURL(url), let host = url.host else {
            return nil
        }
        let isPublic = await Task.detached(priority: .utility) {
            EphemeralHTTP.resolvesToPublicIP(host)
        }.value
        guard isPublic else { return nil }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = requestTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let session = EphemeralHTTP.makeSession(
            timeout: requestTimeout,
            resourceTimeout: resourceTimeout
        )
        defer { session.invalidateAndCancel() }

        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode)
        else { return nil }

        if let mime = http.mimeType?.lowercased(), !mime.contains("html") && !mime.contains("xml") {
            return nil
        }

        var buffer = Data()
        buffer.reserveCapacity(min(maxBytes, 32_768))
        var chunk = [UInt8]()
        chunk.reserveCapacity(4_096)
        do {
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count >= 4_096 {
                    buffer.append(contentsOf: chunk.prefix(maxBytes - buffer.count))
                    chunk.removeAll(keepingCapacity: true)
                    if buffer.count >= maxBytes { break }
                }
            }
            if !chunk.isEmpty, buffer.count < maxBytes {
                buffer.append(contentsOf: chunk.prefix(maxBytes - buffer.count))
            }
        } catch {
            if error is CancellationError { return nil }
            if !chunk.isEmpty, buffer.count < maxBytes {
                buffer.append(contentsOf: chunk.prefix(maxBytes - buffer.count))
            }
            if buffer.isEmpty { return nil }
        }
        return String(data: buffer, encoding: .utf8) ?? String(data: buffer, encoding: .isoLatin1)
    }

    private nonisolated static func fetchImageData(url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = requestTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        guard let (data, _) = try? await EphemeralHTTP.fetchBoundedData(
            for: request,
            maxBytes: maxImageBytes,
            timeout: requestTimeout
        ),
              data.count > 64,
              NSImage(data: data) != nil
        else { return nil }
        return data
    }

    private nonisolated static func fetchFaviconData(
        for primaryURL: URL?,
        host: String?
    ) async -> Data? {
        if let primaryURL, let data = await fetchImageData(url: primaryURL) {
            return data
        }
        if let host {
            var components = URLComponents(string: "https://www.google.com/s2/favicons")
            components?.queryItems = [
                URLQueryItem(name: "domain", value: host),
                URLQueryItem(name: "sz", value: "64")
            ]
            if let googleURL = components?.url,
               let data = await fetchImageData(url: googleURL) {
                return data
            }
        }
        return nil
    }
}

private struct ClipboardLinkPreviewView: View {
    @Environment(\.metrics) private var metrics
    let url: URL
    let rawText: String
    @State private var entry: ClipboardLinkPreviewCache.Entry?
    @State private var isLoading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let entry {
                    previewCard(entry)
                } else {
                    fallbackCard
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: url) {
            if let hit = ClipboardLinkPreviewCache.shared.cached(for: url) {
                entry = hit
                isLoading = false
                return
            }
            entry = nil
            isLoading = true
            let loaded = await ClipboardLinkPreviewCache.shared.load(url: url)
            guard !Task.isCancelled else { return }
            entry = loaded
            isLoading = false
        }
    }

    @ViewBuilder
    private func previewCard(_ entry: ClipboardLinkPreviewCache.Entry) -> some View {
        VStack(alignment: .leading, spacing: metrics.spacing.lg) {
            if let image = entry.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: metrics.scaled(165))
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                            .strokeBorder(Theme.Colors.cardStroke, lineWidth: 1)
                    )
            }

            HStack(spacing: metrics.spacing.sm) {
                if let favicon = entry.favicon {
                    Image(nsImage: favicon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: metrics.scaled(15), height: metrics.scaled(15))
                        .clipShape(RoundedRectangle(cornerRadius: metrics.scaled(3), style: .continuous))
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: metrics.scaled(12)))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                Text(verbatim: entry.metadata.siteName ?? url.host ?? url.absoluteString)
                    .font(metrics.typography.bar)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(String(localized: "Open Link"), systemImage: "arrow.up.right.square")
                        .font(metrics.typography.keyCap.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Colors.accent)
            }

            if let title = entry.metadata.title, !title.isEmpty {
                Text(verbatim: title)
                    .font(metrics.typography.rowTitle.weight(.semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            if let summary = entry.metadata.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            rawURLBox
        }
        .padding(metrics.spacing.xl)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(Theme.Colors.controlSurface.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .strokeBorder(Theme.Colors.cardStroke, lineWidth: 1)
        )
    }

    private var fallbackCard: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.lg) {
            HStack(spacing: metrics.spacing.md) {
                Image(systemName: "link")
                    .font(.system(size: metrics.scaled(12)))
                    .foregroundStyle(Theme.Colors.textSecondary)
                Text(verbatim: url.host ?? url.absoluteString)
                    .font(metrics.typography.bar)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label(String(localized: "Open Link"), systemImage: "arrow.up.right.square")
                            .font(metrics.typography.keyCap.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Colors.accent)
                }
            }
            rawURLBox
        }
        .padding(metrics.spacing.xl)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(Theme.Colors.controlSurface.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .strokeBorder(Theme.Colors.cardStroke, lineWidth: 1)
        )
    }

    private var rawURLBox: some View {
        Text(verbatim: rawText.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(.system(size: metrics.scaled(11), design: .monospaced))
            .foregroundStyle(Theme.Colors.textTertiary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
