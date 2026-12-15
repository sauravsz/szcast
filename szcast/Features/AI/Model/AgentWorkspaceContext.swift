import Foundation

/// A slash-invocable skill loaded from `SKILL.md` under `.claude/skills` or `.agents/skills`.
struct AgentSkillDescriptor: Identifiable, Equatable, Hashable, Sendable {
    var id: String { slug }
    let slug: String
    let name: String
    let description: String
    let body: String
    let filePath: String
}

/// Loads local Agent skills without bloating subagent prompts.
enum AgentSkillLoader {
    private static let maxBodyBytes = 32_768

    static func loadSkills(
        workDirectory: URL?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [AgentSkillDescriptor] {
        var searchRoots: [URL] = [
            homeDirectory.appendingPathComponent(".claude/skills", isDirectory: true),
            homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true)
        ]
        if let workDirectory {
            searchRoots.append(workDirectory.appendingPathComponent(".claude/skills", isDirectory: true))
            searchRoots.append(workDirectory.appendingPathComponent(".agents/skills", isDirectory: true))
        }

        var bySlug: [String: AgentSkillDescriptor] = [:]
        let fm = FileManager.default
        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for folder in items {
                let skillFile = folder.appendingPathComponent("SKILL.md", isDirectory: false)
                guard fm.fileExists(atPath: skillFile.path),
                      let data = try? Data(contentsOf: skillFile),
                      let raw = String(data: data, encoding: .utf8)
                else { continue }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let folderName = folder.lastPathComponent
                let meta = parseFrontmatter(trimmed, fallbackName: folderName)
                let slug = ChatPrompt.normalizedSlug(meta.name)
                let cappedBody = Self.capUTF8(trimmed, limit: maxBodyBytes)
                bySlug[slug] = AgentSkillDescriptor(
                    slug: slug,
                    name: meta.name,
                    description: meta.description,
                    body: cappedBody,
                    filePath: skillFile.path
                )
            }
        }
        return bySlug.values.sorted { $0.slug < $1.slug }
    }

    static func matchingSkill(_ query: String, among skills: [AgentSkillDescriptor]) -> AgentSkillDescriptor? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = ChatPrompt.normalizedSlug(trimmed)
        return skills.first { $0.slug.caseInsensitiveCompare(trimmed) == .orderedSame }
            ?? skills.first { $0.slug == normalized }
            ?? skills.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    private static func parseFrontmatter(_ content: String, fallbackName: String) -> (name: String, description: String) {
        var name = fallbackName
        var description = ""
        if content.hasPrefix("---") {
            let lines = content.components(separatedBy: .newlines)
            if let endIndex = lines.dropFirst().firstIndex(where: {
                $0.trimmingCharacters(in: .whitespaces) == "---"
            }) {
                for line in lines[1..<endIndex] {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    var val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    val = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if key == "name", !val.isEmpty { name = val }
                    if key == "description", !val.isEmpty { description = val }
                }
            }
        }
        if description.isEmpty {
            description = content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && $0 != "---" && !$0.hasPrefix("#") }
                ?? fallbackName
        }
        return (name, String(description.prefix(160)))
    }

    static func capUTF8(_ text: String, limit: Int) -> String {
        let utf8 = Array(text.utf8)
        guard utf8.count > limit else { return text }
        var end = limit
        while end > 0, (utf8[end] & 0xC0) == 0x80 {
            end -= 1
        }
        let prefix = String(bytes: utf8.prefix(end), encoding: .utf8) ?? ""
        return prefix + "\n\n[Truncated]"
    }
}

/// Opt-in workspace memory loader (`<workdir>/memory/MEMORY.md`, first 200 lines or 25 KB).
enum AgentMemoryLoader {
    static let maxLines = 200
    static let maxBytes = 25_600

    static func loadMemory(workDirectory: URL?) -> String? {
        guard let workDirectory else { return nil }
        let file = workDirectory
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("MEMORY.md", isDirectory: false)
        guard FileManager.default.fileExists(atPath: file.path),
              !AgentPathSafety.isForbiddenSensitivePath(file.path),
              let data = try? Data(contentsOf: file),
              let content = String(data: data, encoding: .utf8)
        else { return nil }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.components(separatedBy: .newlines)
        let lineBounded = lines.prefix(maxLines).joined(separator: "\n")
        return AgentSkillLoader.capUTF8(lineBounded, limit: maxBytes)
    }
}

/// Fast relative-path index and `@file` mention resolver for an Agent Mode work folder.
enum WorkDirectoryFileIndex {
    private static let skippedFolders: Set<String> = [
        ".git", "node_modules", ".build", "DerivedData", ".swiftpm",
        "Pods", "dist", "build", ".next", ".venv", "__pycache__"
    ]
    private static let maxMentionFileBytes = 12_288
    private static let maxTotalMentionBytes = 24_576

    static func listRelativeFiles(in directory: URL, limit: Int = 400, maxDepth: Int = 5) -> [String] {
        var results: [String] = []
        let canonicalRoot = directory.resolvingSymlinksInPath().standardizedFileURL
        collect(in: canonicalRoot, relativePrefix: "", depth: 0, maxDepth: maxDepth, limit: limit, into: &results)
        return results.sorted()
    }

    private static func collect(
        in dir: URL, relativePrefix: String, depth: Int, maxDepth: Int, limit: Int, into results: inout [String]
    ) {
        guard depth <= maxDepth, results.count < limit else { return }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return }
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard results.count < limit else { return }
            let name = url.lastPathComponent
            if name == ".DS_Store" || skippedFolders.contains(name) { continue }
            if AgentPathSafety.isForbiddenSensitivePath(url.path) { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            if values?.isDirectory == true {
                if name.hasPrefix(".") && name != ".claude" && name != ".agents" && name != ".github" {
                    continue
                }
                collect(in: url, relativePrefix: rel, depth: depth + 1, maxDepth: maxDepth, limit: limit, into: &results)
            } else {
                results.append(rel)
            }
        }
    }

    static func resolveFileMentions(in text: String, workDirectory: URL) -> String? {
        guard text.contains("@") else { return nil }
        let matches = text.matches(of: #/(?:^|\s)@([A-Za-z0-9_.\-\/]+)/#)
        var seen: Set<String> = []
        var blocks: [String] = []
        var totalBytes = 0

        for match in matches {
            let token = String(match.output.1)
            guard !token.isEmpty, seen.insert(token).inserted else { continue }
            guard let target = AgentPathSafety.canonicalize(token, relativeTo: workDirectory),
                  AgentPathSafety.isWithin(target, directory: workDirectory),
                  !AgentPathSafety.isForbiddenSensitivePath(target.path)
            else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir),
                  !isDir.boolValue,
                  let data = try? Data(contentsOf: target),
                  let content = String(data: data, encoding: .utf8)
            else { continue }
            let remaining = maxTotalMentionBytes - totalBytes
            guard remaining > 256 else { break }
            let excerpt = AgentSkillLoader.capUTF8(content, limit: min(maxMentionFileBytes, remaining))
            totalBytes += excerpt.utf8.count
            blocks.append("### File: \(token)\n```\n\(excerpt)\n```")
        }
        guard !blocks.isEmpty else { return nil }
        return "## Referenced Workspace Files\n\n" + blocks.joined(separator: "\n\n")
    }
}

/// Workspace path canonicalization and mandatory credential/secret redaction guards.
enum AgentPathSafety {
    private static let forbiddenPathFragments = [
        ".kdbx", ".kdb", ".keyx", ".keyfile", "keesz", "bitwarden", "vault-cache.json",
        ".secrets.sealed", "totp-secrets", "bitwarden-secrets", "szcast/totp", ".2fas", ".1pux",
        "com.sauravsz.szcast.keesz", "com.sauravsz.szcast.bitwarden", "com.sauravsz.szcast.totp",
        "/.ssh/", "/library/keychains/"
    ]

    private static let forbiddenCommandPatterns = [
        ".kdbx", ".kdb", ".keyx", "keesz", "bitwarden", "vault-cache.json", "accounts.json", ".secrets.sealed",
        "totp-secrets", "bitwarden-secrets", ".2fas", ".1pux",
        "security find-generic-password", "security find-internet-password",
        "security dump-keychain"
    ]

    static func canonicalize(_ rawPath: String, relativeTo workDirectory: URL?) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url: URL
        if (expanded as NSString).isAbsolutePath {
            url = URL(fileURLWithPath: expanded)
        } else if let workDirectory {
            url = workDirectory.appendingPathComponent(expanded)
        } else {
            return nil
        }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func isWithin(_ target: URL, directory: URL) -> Bool {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = target.standardizedFileURL.resolvingSymlinksInPath().path
        if candidate == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return candidate.hasPrefix(prefix)
    }

    static func isForbiddenSensitivePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.hasSuffix("/accounts.json") || lower == "accounts.json" {
            return true
        }
        return forbiddenPathFragments.contains { lower.contains($0) }
    }

    static func containsForbiddenSensitiveCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        if forbiddenCommandPatterns.contains(where: { lower.contains($0) }) {
            return true
        }
        // Catch trivial shell obfuscation like `k''eesz` or `b\itwarden`.
        let dequoted = lower.replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\\", with: "")
        return forbiddenCommandPatterns.contains(where: { dequoted.contains($0) })
    }
}
