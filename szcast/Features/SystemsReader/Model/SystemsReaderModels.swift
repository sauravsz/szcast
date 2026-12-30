import Foundation
import Observation

enum SystemsReaderSaveLocation: String, CaseIterable, Codable, Sendable, Identifiable {
    case inbox
    case later
    case archive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: return String(localized: "Inbox")
        case .later: return String(localized: "Later")
        case .archive: return String(localized: "Archive")
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: return "tray"
        case .later: return "clock"
        case .archive: return "archivebox"
        }
    }
}

enum SystemsReaderSourceKind: Equatable, Sendable {
    case selection
    case browserTab(appName: String)
    case clipboard
    case manual

    var badgeLabel: String? {
        switch self {
        case .selection:
            return String(localized: "Prefilled from Selection")
        case .browserTab(let appName):
            return String(localized: "Prefilled from \(appName)")
        case .clipboard:
            return String(localized: "Prefilled from Clipboard")
        case .manual:
            return nil
        }
    }

    var systemImage: String {
        switch self {
        case .selection: return "text.cursor"
        case .browserTab: return "globe"
        case .clipboard: return "doc.on.clipboard"
        case .manual: return "link"
        }
    }
}

struct SystemsReaderDetectionResult: Equatable, Sendable {
    let urls: [String]
    let source: SystemsReaderSourceKind
    let title: String?
    let selectionQuote: String?
}

struct SystemsReaderYouTubeSegment: Codable, Equatable, Sendable {
    let startSec: Int?
    let text: String
    var chapterTitle: String?

    enum CodingKeys: String, CodingKey {
        case startSec
        case text
        case chapterTitle
    }
}

struct SystemsReaderYouTubeChapter: Codable, Equatable, Sendable {
    let title: String
    let startSec: Int
}

struct SystemsReaderSavePayload: Codable, Equatable, Sendable {
    let url: String?
    let title: String?
    let text: String?
    let selection: String?
    let note: String?
    let location: String
    let tags: [String]?
    let deferExtraction: Bool?
    let transcriptSegments: [SystemsReaderYouTubeSegment]?
    let chapters: [SystemsReaderYouTubeChapter]?

    init(
        url: String?,
        title: String?,
        text: String?,
        selection: String?,
        note: String?,
        location: String,
        tags: [String]?,
        deferExtraction: Bool? = nil,
        transcriptSegments: [SystemsReaderYouTubeSegment]? = nil,
        chapters: [SystemsReaderYouTubeChapter]? = nil
    ) {
        self.url = url
        self.title = title
        self.text = text
        self.selection = selection
        self.note = note
        self.location = location
        self.tags = tags
        self.deferExtraction = deferExtraction
        self.transcriptSegments = transcriptSegments
        self.chapters = chapters
    }
}

struct SystemsReaderDocumentDetailResponse: Decodable, Equatable, Sendable {
    struct DocumentStatus: Decodable, Equatable, Sendable {
        let id: String
        let transcriptJson: [SystemsReaderYouTubeSegment]?

        enum CodingKeys: String, CodingKey {
            case id
            case transcriptJson = "transcript_json"
        }
    }

    let ok: Bool?
    let document: DocumentStatus?
}

struct SystemsReaderPendingTranscriptDoc: Codable, Equatable, Sendable {
    let id: String
    let url: String?
    let title: String?
    let youtubeVideoId: String?
    let chaptersJson: [SystemsReaderYouTubeChapter]?

    enum CodingKeys: String, CodingKey {
        case id
        case url
        case title
        case youtubeVideoId = "youtube_video_id"
        case chaptersJson = "chapters_json"
    }
}

struct SystemsReaderDocumentsResponse: Decodable, Equatable, Sendable {
    let ok: Bool?
    let documents: [SystemsReaderPendingTranscriptDoc]?
}

struct SystemsReaderPatchTranscriptPayload: Codable, Equatable, Sendable {
    let transcriptSegments: [SystemsReaderYouTubeSegment]
    let chapters: [SystemsReaderYouTubeChapter]?
}

struct SystemsReaderYouTubeExtractionResult: Equatable, Sendable {
    let segments: [SystemsReaderYouTubeSegment]
    let chapters: [SystemsReaderYouTubeChapter]
    let source: String
}

struct SystemsReaderSaveResponse: Decodable, Equatable, Sendable {
    let ok: Bool
    let id: String?
    let title: String?
    let location: String?
    let duplicate: Bool?
    let extracted: Bool?
    let fallbackReason: String?
    let readerUrl: String?
    let error: String?
}

struct SystemsReaderActionOutcome: Equatable, Sendable {
    let success: Bool
    let message: String
    let savedTitle: String?
    let readerURL: URL?
}

enum SystemsReaderURLParser {
    static let defaultBaseURL = "https://systems-reader.vercel.app"

    private static let linkRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"https?://[^\s<>"']+"#, options: [.caseInsensitive])
    }()

    /// Validates an HTTP or HTTPS URL string and normalizes trailing whitespace.
    static func cleanHTTPURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.url?.absoluteString
    }

    /// Extracts deduplicated HTTP/HTTPS URLs in appearance order from multi-line or noisy text.
    static func extractHTTPURLs(from text: String) -> [String] {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, let regex = linkRegex else { return [] }

        let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        var results: [String] = []
        var seen: Set<String> = []

        for match in regex.matches(in: normalized, options: [], range: nsRange) {
            guard let range = Range(match.range, in: normalized) else { continue }
            var candidate = String(normalized[range])
            while let last = candidate.last {
                if [".", ",", ";", ":", "!", "?"].contains(last) {
                    candidate.removeLast()
                } else if last == ")",
                          candidate.filter({ $0 == ")" }).count > candidate.filter({ $0 == "(" }).count {
                    candidate.removeLast()
                } else if last == "]",
                          candidate.filter({ $0 == "]" }).count > candidate.filter({ $0 == "[" }).count {
                    candidate.removeLast()
                } else {
                    break
                }
            }
            if let valid = cleanHTTPURL(candidate), seen.insert(valid).inserted {
                results.append(valid)
            }
        }
        return results
    }

    static func firstHTTPURL(from text: String) -> String? {
        extractHTTPURLs(from: text).first
    }

    /// Validates and canonicalizes the base Systems Reader instance origin URL.
    static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? defaultBaseURL : trimmed
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty,
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1"].contains(host.lowercased())) else {
            return nil
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func parseTags(_ raw: String) -> [String] {
        var seen: Set<String> = []
        var cleaned: [String] = []
        for token in raw.split(separator: ",") {
            var tag = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if tag.hasPrefix("#") {
                tag.removeFirst()
            }
            let normalized = tag.lowercased()
            if !normalized.isEmpty && seen.insert(normalized).inserted {
                cleaned.append(normalized)
            }
        }
        return cleaned
    }

    private static let youtubeIDRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "^[A-Za-z0-9_-]{11}$", options: [])
    }()

    /// Extracts the 11-character YouTube video ID from watch, youtu.be, shorts, live, or embed URLs.
    static func extractYouTubeVideoID(from rawURL: String) -> String? {
        guard let clean = cleanHTTPURL(rawURL),
              let components = URLComponents(string: clean),
              let host = components.host?.lowercased() else {
            return nil
        }

        let normalizedHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        var candidate: String?

        if normalizedHost == "youtu.be" {
            candidate = components.path.split(separator: "/").first.map(String.init)
        } else if normalizedHost == "youtube.com" || normalizedHost == "m.youtube.com" || normalizedHost == "music.youtube.com" {
            let parts = components.path.split(separator: "/").map(String.init)
            if parts.first == "shorts" || parts.first == "live" || parts.first == "embed", parts.count >= 2 {
                candidate = parts[1]
            } else if let vParam = components.queryItems?.first(where: { $0.name == "v" })?.value {
                candidate = vParam
            }
        }

        guard let id = candidate,
              let regex = youtubeIDRegex,
              regex.firstMatch(in: id, options: [], range: NSRange(location: 0, length: id.utf16.count)) != nil else {
            return nil
        }
        return id
    }

    static func canonicalYouTubeURL(videoID: String) -> String {
        "https://www.youtube.com/watch?v=\(videoID)"
    }
}

@Observable
@MainActor
final class SystemsReaderDraft {
    enum Field: Hashable {
        case urls
        case location
        case tags
        case note
        case apiKey
    }

    var urlsText: String
    var detectedSource: SystemsReaderSourceKind
    var detectedTitle: String?
    var selectionQuote: String?
    var tagsText: String
    var noteText: String
    var location: SystemsReaderSaveLocation
    var apiKeyInput: String
    var isSubmitting: Bool = false
    var errorMessage: String?
    var focusedField: Field? = .urls

    init(
        urlsText: String = "",
        detectedSource: SystemsReaderSourceKind = .manual,
        detectedTitle: String? = nil,
        selectionQuote: String? = nil,
        tagsText: String = "",
        noteText: String = "",
        location: SystemsReaderSaveLocation = .inbox,
        apiKeyInput: String = ""
    ) {
        self.urlsText = urlsText
        self.detectedSource = detectedSource
        self.detectedTitle = detectedTitle
        self.selectionQuote = selectionQuote
        self.tagsText = tagsText
        self.noteText = noteText
        self.location = location
        self.apiKeyInput = apiKeyInput
    }

    var parsedURLs: [String] {
        SystemsReaderURLParser.extractHTTPURLs(from: urlsText)
    }

    var canSubmit: Bool {
        !isSubmitting && (!parsedURLs.isEmpty || !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func advanceFocus(backwards: Bool, needsAPIKey: Bool) {
        let order: [Field] = needsAPIKey
            ? [.urls, .location, .tags, .note, .apiKey]
            : [.urls, .location, .tags, .note]
        guard let current = focusedField, let idx = order.firstIndex(of: current) else {
            focusedField = backwards ? order.last : order.first
            return
        }
        let nextIdx = backwards
            ? (idx - 1 + order.count) % order.count
            : (idx + 1) % order.count
        focusedField = order[nextIdx]
    }
}
