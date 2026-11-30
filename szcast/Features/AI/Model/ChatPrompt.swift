import Foundation

/// A placeholder declared inside a prompt template as `@{{name}}` or `@{{name|default}}`.
struct ChatPromptVariable: Equatable, Hashable, Identifiable, Sendable {
    let name: String
    let defaultValue: String
    let isMultiline: Bool

    var id: String { name }

    static func inferMultiline(name: String, defaultValue: String) -> Bool {
        if defaultValue.contains("\n") { return true }
        let lower = name.lowercased()
        let multilineKeywords = [
            "text", "content", "body", "code", "prompt", "topic",
            "notes", "article", "passage", "selection", "input", "context", "draft"
        ]
        return multilineKeywords.contains { lower.contains($0) }
    }
}

enum ChatPromptError: Error, LocalizedError, Equatable {
    case emptyName
    case emptyBody
    case invalidCharacter
    case storageUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyName:
            return String(localized: "Give the prompt a name.")
        case .emptyBody:
            return String(localized: "Write the prompt text or template.")
        case .invalidCharacter:
            return String(localized: "The name contains a character szcast can't store.")
        case .storageUnavailable:
            return String(localized: "szcast couldn't save to its prompts file.")
        }
    }
}

/// Reusable prompt template supporting `@{{variable}}`, `@{{variable|default}}`, and `@{{TODAY}}`.
struct ChatPrompt: Codable, Hashable, Identifiable, Sendable {
    static let sfSymbol = "text.badge.plus"

    let id: UUID
    var slug: String
    var name: String
    var iconSymbol: String?
    var body: String
    var isBuiltIn: Bool
    var createdAt: Date

    var symbol: String { iconSymbol ?? Self.sfSymbol }
    var variables: [ChatPromptVariable] { ChatPromptTemplateEngine.variables(in: body) }

    init(
        id: UUID = UUID(),
        slug: String = "",
        name: String,
        iconSymbol: String? = nil,
        body: String,
        isBuiltIn: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.slug = slug.isEmpty ? Self.normalizedSlug(name) : Self.normalizedSlug(slug)
        self.name = name
        self.iconSymbol = iconSymbol
        self.body = body
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let rawSlug = try container.decodeIfPresent(String.self, forKey: .slug) ?? ""
        slug = rawSlug.isEmpty ? Self.normalizedSlug(name) : Self.normalizedSlug(rawSlug)
        iconSymbol = try container.decodeIfPresent(String.self, forKey: .iconSymbol)
        body = try container.decode(String.self, forKey: .body)
        isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    static func normalizedSlug(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleaned = lowered.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return "-"
        }
        let collapsed = String(cleaned).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "prompt" : collapsed
    }

    static func precedes(_ lhs: ChatPrompt, _ rhs: ChatPrompt) -> Bool {
        if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    static let starterPrompts: [ChatPrompt] = {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        return [
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
                slug: "summarize",
                name: "Summarize",
                iconSymbol: "text.alignleft",
                body: "Summarize the following clearly with key takeaways and action items:\n\n@{{content}}",
                isBuiltIn: true,
                createdAt: epoch
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
                slug: "translate",
                name: "Translate",
                iconSymbol: "globe",
                body: "Translate the following into @{{language|English}}, preserving tone and formatting:\n\n@{{text}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(1)
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
                slug: "explain",
                name: "Explain",
                iconSymbol: "lightbulb",
                body: "Explain the following clearly with concrete examples and intuition:\n\n@{{topic}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(2)
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
                slug: "fix-grammar",
                name: "Fix Grammar",
                iconSymbol: "checkmark.seal",
                body: "Fix grammar, spelling, and awkward phrasing while preserving the author's voice:\n\n@{{text}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(3)
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000005")!,
                slug: "improve-writing",
                name: "Improve Writing",
                iconSymbol: "wand.and.stars",
                body: "Improve clarity, flow, and structure without changing the core meaning:\n\n@{{text}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(4)
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000006")!,
                slug: "change-tone",
                name: "Change Tone",
                iconSymbol: "theatermasks",
                body: "Rewrite the following in a @{{tone|professional and direct}} tone:\n\n@{{text}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(5)
            ),
            ChatPrompt(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000007")!,
                slug: "change-length",
                name: "Change Length",
                iconSymbol: "arrow.up.and.down",
                body: "Rewrite the following to be @{{length|more concise (~50% shorter)}} "
                    + "without losing key points:\n\n@{{text}}",
                isBuiltIn: true,
                createdAt: epoch.addingTimeInterval(6)
            )
        ]
    }()
}

/// Parses and expands ChatWise-style `@{{variable_name}}` templates and `@{{TODAY}}` tokens.
enum ChatPromptTemplateEngine {
    private static let builtInDateTokens: Set<String> = ["TODAY", "DATE", "TIME", "NOW"]

    static func variables(in template: String) -> [ChatPromptVariable] {
        var result: [ChatPromptVariable] = []
        var seen: Set<String> = []
        let regex = #/@\{\{\s*([A-Za-z0-9_.\- ]+?)(?:\|([^\}]*))?\s*\}\}/#
        for match in template.matches(of: regex) {
            let name = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !builtInDateTokens.contains(name.uppercased()) else { continue }
            guard seen.insert(name).inserted else { continue }
            let fallback = match.output.2.map { String($0) } ?? ""
            result.append(
                ChatPromptVariable(
                    name: name,
                    defaultValue: fallback,
                    isMultiline: ChatPromptVariable.inferMultiline(name: name, defaultValue: fallback)
                )
            )
        }
        return result
    }

    static func resolve(_ template: String, values: [String: String], now: Date = Date()) -> String {
        let regex = #/@\{\{\s*([A-Za-z0-9_.\- ]+?)(?:\|([^\}]*))?\s*\}\}/#
        return template.replacing(regex) { match in
            let name = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = name.uppercased()
            if let explicit = values[name], !explicit.isEmpty {
                return explicit
            }
            if builtInDateTokens.contains(upper) {
                return builtInValue(for: upper, now: now)
            }
            if let explicit = values[name] {
                return explicit
            }
            return match.output.2.map { String($0) } ?? ""
        }
    }

    static func urlCandidate(in value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"), !trimmed.contains(" ") else { return nil }
        guard trimmed.lowercased().hasPrefix("https://") || trimmed.lowercased().hasPrefix("http://"),
              let url = URL(string: trimmed),
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    private static func builtInValue(for token: String, now: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        switch token {
        case "TODAY":
            return iso.string(from: now)
        case "DATE":
            return now.formatted(date: .abbreviated, time: .omitted)
        case "TIME":
            return now.formatted(date: .omitted, time: .shortened)
        case "NOW":
            return now.formatted(date: .abbreviated, time: .shortened)
        default:
            return ""
        }
    }
}

/// Fetches a readable text excerpt when a user pastes an `http(s)://` URL into a prompt variable.
enum ChatPromptURLFetcher {
    static let maxBytes = 48_000

    static func fetchReadableText(from url: URL) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) szcast/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return ""
        }
        let mime = response.mimeType?.lowercased() ?? ""
        let extracted = mime.contains("html") ? stripHTML(raw) : raw
        if extracted.utf8.count <= maxBytes {
            return extracted
        }
        let bytes = Array(extracted.utf8)
        var end = maxBytes
        while end > 0, (bytes[end] & 0xC0) == 0x80 {
            end -= 1
        }
        let prefix = String(bytes: bytes.prefix(end), encoding: .utf8) ?? ""
        return prefix + "\n\n[Truncated]"
    }

    private static func stripHTML(_ html: String) -> String {
        var cleaned = html
            .replacing(#/(?is)<(script|style|noscript|svg)[^>]*>.*?</\1>/#, with: " ")
            .replacing(#/(?i)<(br|p|div|li|h[1-6]|tr)[^>]*>/#, with: "\n")
            .replacing(#/<[^>]+>/#, with: " ")
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"),
            ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")
        ]
        for (entity, replacement) in entities {
            cleaned = cleaned.replacingOccurrences(of: entity, with: replacement)
        }
        return cleaned
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
