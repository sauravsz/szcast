import CoreFoundation
import Foundation

/// Imports macOS Text Replacements from `NSGlobalDomain` into `szcast` snippets.
enum TextReplacementSnippetImport {
    static let defaultFolder = "Text Replacements"

    static func parse(_ value: Any?, folder: String? = defaultFolder) -> [Snippet] {
        guard let items = value as? [[String: Any]] else { return [] }
        let cleanFolder = SnippetFolderPath.sanitized(folder)
        return items.compactMap { item in
            if let enabled = item["on"] as? Bool, !enabled { return nil }
            if let enabledNumber = item["on"] as? NSNumber, enabledNumber.intValue == 0 {
                return nil
            }
            guard let rawShortcut = item["shortcut"] as? String,
                let phrase = item["phrase"] as? String
            else { return nil }
            let shortcut = rawShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !shortcut.isEmpty, !phrase.isEmpty else { return nil }
            return Snippet(
                name: shortcut,
                text: phrase,
                keyword: shortcut,
                folder: cleanFolder)
        }
    }

    static func loadFromSystem() -> [Snippet] {
        let raw = CFPreferencesCopyValue(
            "NSUserDictionaryReplacementItems" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost)
        return parse(raw)
    }
}

/// Imports Alfred `.alfredsnippets` archives, zip files, loose JSON files, or snippet folders.
enum AlfredSnippetImport {
    static func parseJSON(_ data: Data, fallbackFolder: String? = nil) -> Snippet? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let body = (root["alfredsnippet"] as? [String: Any]) ?? root
        guard let rawName = body["name"] as? String,
            let text = body["snippet"] as? String
        else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !text.isEmpty else { return nil }

        let dontAutoExpand = (body["dontautoexpand"] as? Bool) ?? false
        let rawKeyword = (body["keyword"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword: String? =
            (!dontAutoExpand && rawKeyword?.isEmpty == false) ? rawKeyword : nil
        let rawFolder = (body["category"] as? String) ?? fallbackFolder
        let folder = SnippetFolderPath.sanitized(rawFolder)

        return Snippet(
            name: name,
            text: text,
            keyword: keyword,
            folder: folder)
    }

    static func parseDirectory(_ directoryURL: URL) -> [Snippet] {
        let fm = FileManager.default
        let root = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles])
        else { return [] }

        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "json" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(root.path + "/") else { continue }
            urls.append(resolved)
        }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        let rootName = root.lastPathComponent
        return urls.compactMap { fileURL in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            let parent = fileURL.deletingLastPathComponent()
            let folderName: String? =
                parent.path == root.path ? (rootName == "extracted" ? nil : rootName)
                : parent.lastPathComponent
            return parseJSON(data, fallbackFolder: folderName)
        }
    }

    static func parseURL(_ url: URL) throws -> [Snippet] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        if isDirectory.boolValue {
            return parseDirectory(url)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            let data = try Data(contentsOf: url)
            return parseJSON(data).map { [$0] } ?? []
        }
        if ext == "alfredsnippets" || ext == "zip" {
            return try parseArchive(url)
        }
        return []
    }

    static func parseArchive(_ archiveURL: URL) throws -> [Snippet] {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("szcast-alfred-\(UUID().uuidString)", isDirectory: true)
        let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.path, extractDir.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exit = try process.runObservingExit()
        exit.wait()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let baseFolder = archiveURL.deletingPathExtension().lastPathComponent
        let snippets = parseDirectory(extractDir)
        let cleanBase = SnippetFolderPath.sanitized(baseFolder)
        guard let cleanBase else { return snippets }
        return snippets.map { snippet in
            var copy = snippet
            if copy.folder == nil { copy.folder = cleanBase }
            return copy
        }
    }
}
