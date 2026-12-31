import Foundation

/// The payload a `.szcast` seals; pure, so the harness drives the real layout.
struct BackupBundle: Sendable {
    enum LearningPart: String, CaseIterable, Sendable {
        case ranking
        case emoji
        case calculator
    }

    let root: URL

    init(root: URL) {
        self.root = root
    }

    // MARK: - Layout

    var manifestURL: URL { root.appendingPathComponent("manifest.json") }
    var settingsURL: URL { root.appendingPathComponent("settings.json") }

    private func directory(for category: BackupCategory) -> URL {
        let subpath = category.descriptor.subpath
        guard !subpath.isEmpty else { return root }
        return root.appendingPathComponent(subpath, isDirectory: true)
    }

    var clipboardItemsURL: URL { directory(for: .clipboard).appendingPathComponent("items.jsonl") }
    var clipboardImagesDirectory: URL {
        directory(for: .clipboard).appendingPathComponent("images", isDirectory: true)
    }
    var snippetsDirectory: URL { directory(for: .snippets) }
    var notesDirectory: URL { directory(for: .notes) }

    func learningURL(_ part: LearningPart) -> URL {
        directory(for: .learning).appendingPathComponent("\(part.rawValue).json")
    }

    // MARK: - Writing

    /// Called once before composing; the archive carries no directory a category didn't ask for.
    func prepare(_ categories: Set<BackupCategory>) throws {
        try create(root)
        if categories.contains(.clipboard) { try create(clipboardImagesDirectory) }
        if categories.contains(.snippets) { try create(snippetsDirectory) }
        if categories.contains(.notes) { try create(notesDirectory) }
        if categories.contains(.learning) { try create(directory(for: .learning)) }
    }

    func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    func writeManifest(_ manifest: BackupManifest) throws {
        try write(try Self.encoder.encode(manifest), to: manifestURL)
    }

    func encode<Value: Encodable>(_ value: Value, to url: URL) throws {
        try write(try Self.encoder.encode(value), to: url)
    }

    /// Returns the name actually used; a duplicate or unsafe title is disambiguated, never dropped.
    @discardableResult
    func writeDocument(
        title: String, extension ext: String, contents: String, in directory: URL
    )
        throws -> String
    {
        let name = uniqueName(base: Self.sanitized(title), extension: ext, in: directory)
        try write(Data(contents.utf8), to: directory.appendingPathComponent(name))
        return name
    }

    // MARK: - Clipboard, a line at a time

    /// One clip per line; a newline inside a clip is escaped, so `\n` only ever separates.
    struct ClipboardWriter: ~Copyable {
        private let handle: FileHandle
        /// Compact, not pretty-printed: a pretty object spans lines and breaks the separator.
        private let encoder: JSONEncoder

        init(url: URL) throws {
            FileManager.default.createFile(
                atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            handle = try FileHandle(forWritingTo: url)
            encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
        }

        func write(_ item: BackupClipboardItem) throws {
            var line = try encoder.encode(item)
            line.append(0x0A)
            try handle.write(contentsOf: line)
        }

        deinit { try? handle.close() }
    }

    func clipboardWriter() throws -> ClipboardWriter {
        try ClipboardWriter(url: clipboardItemsURL)
    }

    /// Mapped and decoded lazily, so a gigabyte of history costs one clip of resident memory.
    func clipboardItems() -> some Sequence<BackupClipboardItem> {
        let data = (try? Data(contentsOf: clipboardItemsURL, options: .mappedIfSafe)) ?? Data()
        return Self.lazyClipboardItems(from: data, onLineError: nil)
    }

    /// Streams clipboard entries while surfacing unreadable files and corrupt lines.
    func streamClipboardItems(
        onLineError: (@Sendable (Error?) -> Void)?
    ) throws -> AnySequence<BackupClipboardItem> {
        guard FileManager.default.fileExists(atPath: clipboardItemsURL.path) else {
            return AnySequence([])
        }
        let values = try clipboardItemsURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, values.isRegularFile != false else {
            throw BackupFormatError.unreadable
        }
        let data = try Data(contentsOf: clipboardItemsURL, options: .mappedIfSafe)
        return AnySequence(Self.lazyClipboardItems(from: data, onLineError: onLineError))
    }

    private static func lazyClipboardItems(
        from data: Data,
        onLineError: (@Sendable (Error?) -> Void)?
    ) -> AnySequence<BackupClipboardItem> {
        let lines = sequence(state: data.startIndex) { start -> Data? in
            while start < data.endIndex {
                let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
                let line = data[start..<end]
                start = end < data.endIndex ? end + 1 : data.endIndex
                if !line.isEmpty { return line }
            }
            return nil
        }
        return AnySequence(lines.lazy.compactMap { line in
            do {
                let item = try Self.decoder.decode(BackupClipboardItem.self, from: Data(line))
                guard Self.isValidClipboardItem(item) else {
                    onLineError?(nil)
                    return nil
                }
                return item
            } catch {
                onLineError?(error)
                return nil
            }
        })
    }

    static func isValidClipboardItem(_ item: BackupClipboardItem) -> Bool {
        switch item.kind {
        case .text:
            return item.text != nil
        case .image:
            return item.imageName.map(Self.isSafeName) == true
        case .file:
            guard let path = item.text, !path.isEmpty, !path.contains("\0") else { return false }
            return true
        }
    }

    // MARK: - Reading

    func readManifest() throws(BackupFormatError) -> BackupManifest {
        let values = try? manifestURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true, values?.isRegularFile != false,
            let data = try? Data(contentsOf: manifestURL),
            let manifest = try? Self.decoder.decode(BackupManifest.self, from: data)
        else { throw .unreadable }
        guard !manifest.counts.values.contains(where: { $0 < 0 }) else { throw .unreadable }
        guard manifest.format == BackupManifest.currentFormat else {
            throw .unsupportedFormat(found: manifest.format)
        }
        return manifest
    }

    /// nil rather than a throw: a clip whose image the archive lost is skipped and counted.
    func clipboardImageURL(named name: String) -> URL? {
        guard Self.isSafeName(name) else { return nil }
        let url = clipboardImagesDirectory.appendingPathComponent(name)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true, values?.isRegularFile == true else { return nil }
        return url
    }

    func documents(in directory: URL, extension ext: String) -> [(name: String, contents: String)] {
        readDocuments(in: directory, extension: ext).documents
    }

    func readDocuments(
        in directory: URL, extension ext: String, maxDepth: Int = 3
    ) -> (documents: [(name: String, contents: String)], errors: [String]) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return ([], []) }
        var docs: [(name: String, contents: String)] = []
        var errors: [String] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

        func walk(_ current: URL, relativePrefix: String, depth: Int) {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: current.path)
            } catch {
                errors.append(error.localizedDescription)
                return
            }
            for name in names.sorted() {
                guard Self.isSafeName(name) else { continue }
                let url = current.appendingPathComponent(name)
                let values = try? url.resourceValues(forKeys: keys)
                guard values?.isSymbolicLink != true else { continue }
                let relative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                if values?.isDirectory == true {
                    guard depth < maxDepth else { continue }
                    walk(url, relativePrefix: relative, depth: depth + 1)
                } else if values?.isRegularFile == true,
                    (name as NSString).pathExtension.caseInsensitiveCompare(ext) == .orderedSame
                {
                    do {
                        let contents = try String(contentsOf: url, encoding: .utf8)
                        docs.append((relative, contents))
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
            }
        }

        walk(directory, relativePrefix: "", depth: 0)
        return (docs, errors)
    }

    func readFolderMetadata(in directory: URL, maxDepth: Int = 3) -> [(relativePath: String, data: Data)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        var items: [(relativePath: String, data: Data)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

        func walk(_ current: URL, relativePrefix: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: current.path) else {
                return
            }
            for name in names.sorted() {
                guard Self.isSafeName(name) else { continue }
                let url = current.appendingPathComponent(name)
                let values = try? url.resourceValues(forKeys: keys)
                guard values?.isSymbolicLink != true else { continue }
                let relative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                if values?.isDirectory == true {
                    guard depth < maxDepth else { continue }
                    walk(url, relativePrefix: relative, depth: depth + 1)
                } else if values?.isRegularFile == true, name == "_folder.json",
                    let data = try? Data(contentsOf: url)
                {
                    items.append((relative, data))
                }
            }
        }

        walk(directory, relativePrefix: "", depth: 0)
        return items
    }

    /// Copies Markdown (and optional snippet `_folder.json`) recursively while refusing symlinks escaping `source`.
    static func copyDocuments(
        from source: URL,
        to destination: URL,
        includeFolderMetadata: Bool = false,
        maxDepth: Int = 3
    ) throws -> Int {
        let fm = FileManager.default
        let sourceRoot = source.resolvingSymlinksInPath().standardizedFileURL
        guard fm.fileExists(atPath: sourceRoot.path) else { return 0 }
        let rootPrefix = sourceRoot.path.hasSuffix("/") ? sourceRoot.path : sourceRoot.path + "/"
        var copied = 0

        func walk(_ current: URL, relativePrefix: String, depth: Int) throws {
            let names = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            for name in names.sorted() {
                guard isSafeName(name) else { continue }
                let entryURL = current.appendingPathComponent(name)
                let resolved = entryURL.resolvingSymlinksInPath().standardizedFileURL
                // Prevent symlink escapes outside the canonical source directory.
                guard resolved.path.hasPrefix(rootPrefix) else { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else { continue }
                let relative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                if isDir.boolValue {
                    guard depth < maxDepth else { continue }
                    try walk(resolved, relativePrefix: relative, depth: depth + 1)
                } else {
                    let isMarkdown =
                        (name as NSString).pathExtension.caseInsensitiveCompare("md") == .orderedSame
                    let isFolderMeta = includeFolderMetadata && name == "_folder.json"
                    guard isMarkdown || isFolderMeta else { continue }
                    let target = destination.appendingPathComponent(relative)
                    try fm.createDirectory(
                        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: target.path) {
                        try fm.removeItem(at: target)
                    }
                    try fm.copyItem(at: resolved, to: target)
                    if isMarkdown { copied += 1 }
                }
            }
        }

        try walk(sourceRoot, relativePrefix: "", depth: 0)
        return copied
    }

    func decodeLearning<Value: Decodable>(_ part: LearningPart, as type: Value.Type) -> Value? {
        try? decodeLearningIfPresent(part, as: type)
    }

    func decodeLearningIfPresent<Value: Decodable>(
        _ part: LearningPart, as type: Value.Type
    ) throws -> Value? {
        let url = learningURL(part)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
            throw BackupFormatError.unreadable
        }
        let data = try Data(contentsOf: url)
        return try Self.decoder.decode(Value.self, from: data)
    }

    // MARK: - Coding

    /// ISO-8601 dates, so a backup stays readable by eye and by anything but this decoder.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Names

    /// A note or snippet title becomes a filename here, so path separators cannot survive it.
    static func sanitized(_ title: String) -> String {
        let cleaned = title.components(separatedBy: Self.forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Leading dots hide the file and spell `..`; an empty result still needs a name.
        let withoutDots = String(cleaned.drop { $0 == "." })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = String(withoutDots.prefix(120))
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    /// Flattens a nested relative document path into a note title accepted by `NotesRepository`.
    static func documentTitle(from relativePath: String) -> String {
        let last = URL(fileURLWithPath: relativePath).lastPathComponent
        // Foundation's deletingPathExtension leaves dot-only stems like `...md` intact.
        let stem = last.lowercased().hasSuffix(".md")
            ? String(last.dropLast(3))
            : (last as NSString).deletingPathExtension
        return sanitized(stem)
    }

    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".")
            && name.rangeOfCharacter(from: Self.forbidden) == nil
    }

    private static let forbidden = CharacterSet(charactersIn: "/:\\\0")

    private func uniqueName(base: String, extension ext: String, in directory: URL) -> String {
        var candidate = "\(base).\(ext)"
        var suffix = 1
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            suffix += 1
            candidate = "\(base) \(suffix).\(ext)"
        }
        return candidate
    }

    private func create(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
