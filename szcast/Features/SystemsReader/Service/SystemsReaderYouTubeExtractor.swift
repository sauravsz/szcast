import Darwin
import Foundation
import OSLog

/// Extracts clean, timestamp-synced YouTube transcripts locally from the Mac:
/// 1. Primary: Gistly / Supadata API (`api.gist.ly` / `api.supadata.ai`) when an API key is configured.
/// 2. Fallback 1: Local `yt-dlp` binary (`/opt/homebrew/bin/yt-dlp` / `/usr/local/bin/yt-dlp`) via macOS residential IP.
/// 3. Fallback 2: YouTube InnerTube `IOS` player API + caption track download.
enum SystemsReaderYouTubeExtractor: Sendable {
    typealias CommandRunner = @Sendable ([String], TimeInterval) async -> String?

    struct RawCue: Equatable, Sendable {
        let startSec: Int
        let text: String
    }

    struct YtDlpMetadata: Equatable, Sendable {
        let captionURL: URL?
        let chapters: [SystemsReaderYouTubeChapter]
    }

    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "YouTubeTranscript")

    static let defaultYtDlpPaths = [
        "/opt/homebrew/bin/yt-dlp",
        "/usr/local/bin/yt-dlp",
    ]

    /// End-to-end extraction pipeline (`Gistly` primary -> `yt-dlp` fallback -> `InnerTube` fallback).
    static func extract(
        for urlString: String,
        gistlyAPIKey: String?,
        existingChapters: [SystemsReaderYouTubeChapter] = [],
        transport: @escaping SystemsReaderService.RequestTransport,
        ytDlpRunner: CommandRunner? = nil
    ) async -> SystemsReaderYouTubeExtractionResult? {
        guard let videoID = SystemsReaderURLParser.extractYouTubeVideoID(from: urlString) else {
            return nil
        }
        let watchURL = SystemsReaderURLParser.canonicalYouTubeURL(videoID: videoID)

        // 1. Primary: Gistly / Supadata API if configured
        if let token = gistlyAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty,
           let gistlyResult = await fetchViaGistlyOrSupadata(
               watchURL: watchURL,
               apiKey: token,
               chapters: existingChapters,
               transport: transport
           ) {
            return gistlyResult
        }

        // 2. Fallback 1: Local yt-dlp on Mac residential IP
        let runner = ytDlpRunner ?? defaultYtDlpRunner
        if let ytdlpResult = await fetchViaYtDlp(
            watchURL: watchURL,
            existingChapters: existingChapters,
            transport: transport,
            commandRunner: runner
        ) {
            return ytdlpResult
        }

        // 3. Fallback 2: Native Swift InnerTube IOS player API
        if let innerTubeResult = await fetchViaInnerTube(
            videoID: videoID,
            existingChapters: existingChapters,
            transport: transport
        ) {
            return innerTubeResult
        }

        return nil
    }

    // MARK: - 1. Gistly / Supadata Primary

    private static func fetchViaGistlyOrSupadata(
        watchURL: String,
        apiKey: String,
        chapters: [SystemsReaderYouTubeChapter],
        transport: @escaping SystemsReaderService.RequestTransport
    ) async -> SystemsReaderYouTubeExtractionResult? {
        let baseEndpoints = apiKey.hasPrefix("sd_")
            ? [
                ("supadata", "https://api.supadata.ai/v1/youtube/transcript"),
                ("gistly", "https://api.gist.ly/youtube/transcript"),
            ]
            : [
                ("gistly", "https://api.gist.ly/youtube/transcript"),
                ("supadata", "https://api.supadata.ai/v1/youtube/transcript"),
            ]

        for (label, base) in baseEndpoints {
            var components = URLComponents(string: base)
            components?.queryItems = [
                URLQueryItem(name: "url", value: watchURL),
                URLQueryItem(name: "text", value: "false"),
            ]
            guard let targetURL = components?.url else { continue }

            var request = URLRequest(url: targetURL)
            request.httpMethod = "GET"
            request.timeoutInterval = 10
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, http) = try await transport(request)
                guard (200...299).contains(http.statusCode) else {
                    logger.debug("\(label, privacy: .public) status=\(http.statusCode)")
                    continue
                }
                let segments = parseGistlyPayload(data, chapters: chapters)
                if !segments.isEmpty {
                    logger.info("Extracted YouTube transcript via \(label, privacy: .public) (\(segments.count) segments)")
                    return SystemsReaderYouTubeExtractionResult(
                        segments: segments,
                        chapters: chapters,
                        source: label
                    )
                }
            } catch {
                logger.debug("\(label, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            }
        }
        return nil
    }

    // MARK: - 2. yt-dlp Fallback

    private static func fetchViaYtDlp(
        watchURL: String,
        existingChapters: [SystemsReaderYouTubeChapter],
        transport: @escaping SystemsReaderService.RequestTransport,
        commandRunner: CommandRunner
    ) async -> SystemsReaderYouTubeExtractionResult? {
        let args = [
            "--no-warnings",
            "--skip-download",
            "--no-playlist",
            "-J",
            watchURL,
        ]
        guard let jsonString = await commandRunner(args, 30),
              let jsonData = jsonString.data(using: .utf8),
              let meta = parseYtDlpMetadata(jsonData, existingChapters: existingChapters),
              let captionURL = meta.captionURL else {
            return nil
        }

        var request = URLRequest(url: captionURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        do {
            let (captionData, http) = try await transport(request)
            guard (200...299).contains(http.statusCode) else {
                logger.debug("yt-dlp timedtext HTTP status=\(http.statusCode)")
                return nil
            }
            let segments = parseTimedTextPayload(captionData, chapters: meta.chapters)
            guard !segments.isEmpty else { return nil }
            logger.info("Extracted YouTube transcript via yt-dlp (\(segments.count) segments)")
            return SystemsReaderYouTubeExtractionResult(
                segments: segments,
                chapters: meta.chapters,
                source: "yt-dlp"
            )
        } catch {
            logger.debug("yt-dlp timedtext fetch error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    @Sendable
    static func defaultYtDlpRunner(_ args: [String], timeoutSeconds: TimeInterval) async -> String? {
        guard let binaryPath = resolveYtDlpPath() else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: binaryPath)
                process.arguments = args
                let stdout = Pipe()
                process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice

                let readHandle = stdout.fileHandleForReading
                let state = YtDlpRunState(readHandle: readHandle, continuation: continuation)

                readHandle.readabilityHandler = { handle in
                    let chunk = state.readChunkIfOpen { handle.availableData }
                    if let chunk {
                        state.absorb(chunk)
                    }
                }
                process.terminationHandler = { finishedProcess in
                    state.markExited(status: finishedProcess.terminationStatus)
                }

                do {
                    try process.run()
                    state.setPID(process.processIdentifier)
                    let timeoutWork = DispatchWorkItem {
                        state.failOrTimeout(sendSignals: true)
                    }
                    state.setTimeoutWork(timeoutWork)
                    DispatchQueue.global(qos: .utility).asyncAfter(
                        deadline: .now() + max(2, timeoutSeconds),
                        execute: timeoutWork
                    )
                } catch {
                    process.terminationHandler = nil
                    state.failOrTimeout(sendSignals: false)
                }
            }
        }
    }

    private static func resolveYtDlpPath() -> String? {
        for path in defaultYtDlpPaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    // MARK: - 3. InnerTube IOS Fallback

    private static func fetchViaInnerTube(
        videoID: String,
        existingChapters: [SystemsReaderYouTubeChapter],
        transport: @escaping SystemsReaderService.RequestTransport
    ) async -> SystemsReaderYouTubeExtractionResult? {
        guard let playerURL = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.3",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.1.0.22B83",
                ],
            ],
            "videoId": videoID,
        ]
        guard let encodedBody = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }

        var request = URLRequest(url: playerURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "com.google.ios.youtube/20.10.3 (iPhone16,2; U; CPU iOS 18_1 like Mac OS X)",
            forHTTPHeaderField: "User-Agent"
        )
        request.httpBody = encodedBody

        do {
            let (data, http) = try await transport(request)
            guard (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let captions = obj["captions"] as? [String: Any],
                  let listRenderer = captions["playerCaptionsTracklistRenderer"] as? [String: Any],
                  let tracks = listRenderer["captionTracks"] as? [[String: Any]],
                  let baseURL = pickPreferredInnerTubeTrackURL(tracks) else {
                return nil
            }

            let fetchURLString = baseURL.contains("fmt=") ? baseURL : "\(baseURL)&fmt=json3"
            guard let captionURL = URL(string: fetchURLString) else { return nil }

            var trackRequest = URLRequest(url: captionURL)
            trackRequest.httpMethod = "GET"
            trackRequest.timeoutInterval = 10
            trackRequest.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

            let (captionData, capHTTP) = try await transport(trackRequest)
            guard (200...299).contains(capHTTP.statusCode) else { return nil }
            let segments = parseTimedTextPayload(captionData, chapters: existingChapters)
            guard !segments.isEmpty else { return nil }
            logger.info("Extracted YouTube transcript via InnerTube (\(segments.count) segments)")
            return SystemsReaderYouTubeExtractionResult(
                segments: segments,
                chapters: existingChapters,
                source: "innertube"
            )
        } catch {
            return nil
        }
    }

    private static func pickPreferredInnerTubeTrackURL(_ tracks: [[String: Any]]) -> String? {
        let candidates = tracks.compactMap { dict -> (url: String, lang: String, isAsr: Bool)? in
            guard let raw = dict["baseUrl"] as? String,
                  let parsed = URL(string: raw),
                  parsed.scheme == "https",
                  let host = parsed.host?.lowercased(),
                  host == "www.youtube.com" || host.hasSuffix(".youtube.com") else {
                return nil
            }
            let lang = (dict["languageCode"] as? String ?? "").lowercased()
            let kind = (dict["kind"] as? String ?? "").lowercased()
            return (raw, lang, kind == "asr")
        }
        return (
            candidates.first { $0.lang.hasPrefix("en") && !$0.isAsr } ??
            candidates.first { $0.lang.hasPrefix("en") } ??
            candidates.first { !$0.isAsr } ??
            candidates.first
        )?.url
    }

    // MARK: - Pure Parsing & Grouping Helpers

    static func parseGistlyPayload(
        _ data: Data,
        chapters: [SystemsReaderYouTubeChapter] = []
    ) -> [SystemsReaderYouTubeSegment] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawContent = root["content"] else {
            return []
        }

        if let textBlock = rawContent as? String {
            let paragraphs = textBlock
                .components(separatedBy: "\n\n")
                .map { cleanWhitespace($0) }
                .filter { !$0.isEmpty }
            let rawSegs = paragraphs.map { SystemsReaderYouTubeSegment(startSec: nil, text: $0) }
            return attachChapters(rawSegs, chapters: chapters)
        }

        guard let chunkArray = rawContent as? [[String: Any]] else {
            return []
        }

        var cues: [RawCue] = []
        for entry in chunkArray {
            guard let rawText = entry["text"] as? String else { continue }
            let clean = cleanWhitespace(decodeHTMLEntities(rawText))
            guard !clean.isEmpty else { continue }

            if let offsetMs = numericDouble(entry["offset"]) {
                guard let sec = safeTimestampSeconds(offsetMs / 1000.0) else { continue }
                cues.append(RawCue(startSec: sec, text: clean))
            } else if let startSec = numericDouble(entry["start"]) {
                guard let sec = safeTimestampSeconds(startSec) else { continue }
                cues.append(RawCue(startSec: sec, text: clean))
            }
        }
        return groupCaptionCues(cues, chapters: chapters)
    }

    static func parseYtDlpMetadata(
        _ data: Data,
        existingChapters: [SystemsReaderYouTubeChapter] = []
    ) -> YtDlpMetadata? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var chapters = existingChapters
        if chapters.isEmpty, let rawChapters = root["chapters"] as? [[String: Any]] {
            var parsed: [SystemsReaderYouTubeChapter] = []
            for ch in rawChapters.prefix(200) {
                guard let titleRaw = ch["title"] as? String,
                      let startRaw = numericDouble(ch["start_time"]),
                      let startSec = safeTimestampSeconds(startRaw) else {
                    continue
                }
                let title = cleanWhitespace(titleRaw)
                if !title.isEmpty {
                    let chapter = SystemsReaderYouTubeChapter(
                        title: String(title.prefix(140)),
                        startSec: startSec
                    )
                    parsed.append(chapter)
                }
            }
            chapters = parsed.sorted { $0.startSec < $1.startSec }
        }

        let subtitles = root["subtitles"] as? [String: Any] ?? [:]
        let autoCaptions = root["automatic_captions"] as? [String: Any] ?? [:]

        let selectedURL =
            pickTrackURLFromLanguageMap(subtitles) ??
            pickTrackURLFromLanguageMap(autoCaptions)

        return YtDlpMetadata(captionURL: selectedURL, chapters: chapters)
    }

    private static func pickTrackURLFromLanguageMap(_ map: [String: Any]) -> URL? {
        let keys = Array(map.keys)
        let prioritizedKeys: [String] =
            keys.filter { $0.lowercased() == "en-orig" } +
            keys.filter { $0.lowercased() == "en" } +
            keys.filter { $0.lowercased().hasPrefix("en-") && $0.lowercased() != "en-orig" }.sorted() +
            keys.filter { !$0.lowercased().hasPrefix("en") }.sorted()

        for key in prioritizedKeys {
            guard let formats = map[key] as? [[String: Any]] else { continue }
            for ext in ["json3", "srv3", "vtt", "ttml"] {
                if let match = formats.first(where: { ($0["ext"] as? String)?.lowercased() == ext }),
                   let raw = match["url"] as? String,
                   let parsed = URL(string: raw),
                   parsed.scheme?.lowercased() == "https" {
                    return parsed
                }
            }
            for entry in formats {
                if let raw = entry["url"] as? String,
                   let parsed = URL(string: raw),
                   parsed.scheme?.lowercased() == "https" {
                    return parsed
                }
            }
        }
        return nil
    }

    static func parseTimedTextPayload(
        _ data: Data,
        chapters: [SystemsReaderYouTubeChapter] = []
    ) -> [SystemsReaderYouTubeSegment] {
        guard let rawText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawText.isEmpty else {
            return []
        }

        if rawText.hasPrefix("{") {
            let cues = parseJSON3Cues(data)
            if !cues.isEmpty {
                return groupCaptionCues(cues, chapters: chapters)
            }
        }

        if rawText.contains("<p ") || rawText.contains("<text ") {
            let cues = parseXMLCues(rawText)
            if !cues.isEmpty {
                return groupCaptionCues(cues, chapters: chapters)
            }
        }

        if rawText.hasPrefix("WEBVTT") || rawText.contains("-->") {
            let cues = parseVTTCues(rawText)
            if !cues.isEmpty {
                return groupCaptionCues(cues, chapters: chapters)
            }
        }

        return []
    }

    private static func parseJSON3Cues(_ data: Data) -> [RawCue] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = obj["events"] as? [[String: Any]] else {
            return []
        }

        var cues: [RawCue] = []
        for event in events {
            guard let startMs = numericDouble(event["tStartMs"]),
                  let segs = event["segs"] as? [[String: Any]] else {
                continue
            }
            let joined = segs.compactMap { $0["utf8"] as? String }.joined()
            let clean = cleanWhitespace(decodeHTMLEntities(joined))
            if !clean.isEmpty, let sec = safeTimestampSeconds(startMs / 1000.0) {
                cues.append(RawCue(startSec: sec, text: clean))
            }
        }
        return cues
    }

    private static let xmlPRegex = try? NSRegularExpression(
        pattern: #"<p\s+t="(\d+)"[^>]*>([\s\S]*?)</p>"#,
        options: []
    )
    private static let xmlTtmlPRegex = try? NSRegularExpression(
        pattern: #"<p\b[^>]*\bbegin="([^"]+)"[^>]*>([\s\S]*?)</p>"#,
        options: []
    )
    private static let xmlSRegex = try? NSRegularExpression(
        pattern: #"<s[^>]*>([\s\S]*?)</s>"#,
        options: []
    )
    private static let xmlTextRegex = try? NSRegularExpression(
        pattern: #"<text\s+start="([^"]+)"[^>]*>([\s\S]*?)</text>"#,
        options: []
    )
    private static let htmlTagRegex = try? NSRegularExpression(
        pattern: #"<[^>]+>"#,
        options: []
    )

    private static func parseXMLCues(_ raw: String) -> [RawCue] {
        var cues: [RawCue] = []
        let fullRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)

        if let pRegex = xmlPRegex {
            for match in pRegex.matches(in: raw, options: [], range: fullRange) {
                guard let msRange = Range(match.range(at: 1), in: raw),
                      let bodyRange = Range(match.range(at: 2), in: raw),
                      let startMs = Double(raw[msRange]) else {
                    continue
                }
                let inner = String(raw[bodyRange])
                var collected = ""
                if let sRegex = xmlSRegex {
                    let innerRange = NSRange(inner.startIndex..<inner.endIndex, in: inner)
                    for sMatch in sRegex.matches(in: inner, options: [], range: innerRange) {
                        if let textRange = Range(sMatch.range(at: 1), in: inner) {
                            collected += inner[textRange]
                        }
                    }
                }
                if collected.isEmpty {
                    collected = stripHTMLTags(inner)
                }
                let clean = cleanWhitespace(decodeHTMLEntities(collected))
                if !clean.isEmpty, let sec = safeTimestampSeconds(startMs / 1000.0) {
                    cues.append(RawCue(startSec: sec, text: clean))
                }
            }
        }

        if cues.isEmpty, let tRegex = xmlTextRegex {
            for match in tRegex.matches(in: raw, options: [], range: fullRange) {
                guard let startRange = Range(match.range(at: 1), in: raw),
                      let bodyRange = Range(match.range(at: 2), in: raw),
                      let startSec = Double(raw[startRange]) else {
                    continue
                }
                let clean = cleanWhitespace(decodeHTMLEntities(stripHTMLTags(String(raw[bodyRange]))))
                if !clean.isEmpty, let sec = safeTimestampSeconds(startSec) {
                    cues.append(RawCue(startSec: sec, text: clean))
                }
            }
        }

        if cues.isEmpty, let ttmlRegex = xmlTtmlPRegex {
            for match in ttmlRegex.matches(in: raw, options: [], range: fullRange) {
                guard let beginRange = Range(match.range(at: 1), in: raw),
                      let bodyRange = Range(match.range(at: 2), in: raw),
                      let startSec = parseTTMLTimestampSeconds(String(raw[beginRange])) else {
                    continue
                }
                let bodyText = stripHTMLTags(String(raw[bodyRange]))
                let clean = cleanWhitespace(decodeHTMLEntities(bodyText))
                if !clean.isEmpty {
                    cues.append(RawCue(startSec: startSec, text: clean))
                }
            }
        }

        return cues
    }

    private static func parseVTTCues(_ raw: String) -> [RawCue] {
        let lines = raw.components(separatedBy: .newlines)
        var cues: [RawCue] = []
        var activeStart: Int?
        var activeLines: [String] = []
        var lastPushedText = ""

        func flushCue() {
            guard let sec = activeStart else {
                activeLines = []
                return
            }
            let text = cleanWhitespace(decodeHTMLEntities(stripHTMLTags(activeLines.joined(separator: " "))))
            if !text.isEmpty && text != lastPushedText {
                cues.append(RawCue(startSec: sec, text: text))
                lastPushedText = text
            }
            activeStart = nil
            activeLines = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                flushCue()
                continue
            }
            if trimmed.contains("-->"),
               let startPart = trimmed.components(separatedBy: "-->").first,
               let sec = parseTimestampSeconds(startPart) {
                flushCue()
                activeStart = sec
                continue
            }
            if activeStart != nil {
                activeLines.append(trimmed)
            }
        }
        flushCue()
        return cues
    }

    static func groupCaptionCues(
        _ cues: [RawCue],
        chapters: [SystemsReaderYouTubeChapter] = []
    ) -> [SystemsReaderYouTubeSegment] {
        guard !cues.isEmpty else { return [] }
        let sorted = cues.sorted { $0.startSec < $1.startSec }
        var grouped: [SystemsReaderYouTubeSegment] = []

        var bufText = ""
        var bufStart = sorted[0].startSec
        var lastSec = sorted[0].startSec
        var wordCount = 0

        func flush() {
            let clean = cleanWhitespace(bufText)
            if !clean.isEmpty {
                grouped.append(SystemsReaderYouTubeSegment(startSec: bufStart, text: clean))
            }
            bufText = ""
            wordCount = 0
        }

        for cue in sorted {
            let cleanCue = cleanWhitespace(cue.text)
            guard !cleanCue.isEmpty else { continue }

            if bufText.isEmpty {
                bufStart = cue.startSec
                lastSec = cue.startSec
            }

            let gapSec = cue.startSec - lastSec
            if !bufText.isEmpty &&
                (gapSec > 8 || (cue.startSec - bufStart >= 24 && wordCount >= 20) || wordCount >= 70) {
                flush()
                bufStart = cue.startSec
            }

            bufText = bufText.isEmpty ? cleanCue : "\(bufText) \(cleanCue)"
            wordCount = bufText.split { $0.isWhitespace }.count
            lastSec = cue.startSec

            if wordCount >= 18, endsSentence(cleanCue) {
                flush()
            }
        }
        flush()

        return attachChapters(grouped, chapters: chapters)
    }

    private static func attachChapters(
        _ segments: [SystemsReaderYouTubeSegment],
        chapters: [SystemsReaderYouTubeChapter]
    ) -> [SystemsReaderYouTubeSegment] {
        guard !chapters.isEmpty else { return segments }
        let sortedChapters = chapters.sorted { $0.startSec < $1.startSec }
        return segments.map { seg in
            var copy = seg
            if let sec = seg.startSec {
                copy.chapterTitle = sortedChapters.last(where: { $0.startSec <= sec })?.title
            }
            return copy
        }
    }

    private static let maxTimestampSeconds: Double = 86_400 * 365

    private static func safeTimestampSeconds(_ raw: Double) -> Int? {
        guard raw.isFinite, raw >= 0, raw <= maxTimestampSeconds else { return nil }
        return Int(raw.rounded())
    }

    private static func parseTTMLTimestampSeconds(_ token: String) -> Int? {
        if let colonParsed = parseTimestampSeconds(token) {
            return colonParsed
        }
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.hasSuffix("ms"), let ms = Double(clean.dropLast(2)) {
            return safeTimestampSeconds(ms / 1000.0)
        }
        if clean.hasSuffix("s"), let sec = Double(clean.dropLast()) {
            return safeTimestampSeconds(sec)
        }
        if let sec = Double(clean) {
            return safeTimestampSeconds(sec)
        }
        return nil
    }

    private static func parseTimestampSeconds(_ token: String) -> Int? {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .components(separatedBy: " ").first ?? ""
        let parts = clean.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 {
            return safeTimestampSeconds(parts[0] * 60 + parts[1])
        }
        if parts.count == 3 {
            return safeTimestampSeconds(parts[0] * 3600 + parts[1] * 60 + parts[2])
        }
        return nil
    }

    private static func endsSentence(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"')]}"))
        guard let last = stripped.last else { return false }
        return last == "." || last == "!" || last == "?"
    }

    private static func stripHTMLTags(_ input: String) -> String {
        guard let regex = htmlTagRegex else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: " ")
    }

    private static let htmlHexEntityRegex = try? NSRegularExpression(pattern: "&#x([0-9a-fA-F]+);", options: [])
    private static let htmlDecEntityRegex = try? NSRegularExpression(pattern: "&#(\\d+);", options: [])

    private static func decodeHTMLEntities(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        guard let hexRegex = htmlHexEntityRegex, let decRegex = htmlDecEntityRegex else {
            return s
        }

        for (regex, radix) in [(hexRegex, 16), (decRegex, 10)] {
            let matches = regex.matches(in: s, options: [], range: NSRange(s.startIndex..<s.endIndex, in: s))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: s),
                      let numRange = Range(match.range(at: 1), in: s),
                      let val = UInt32(s[numRange], radix: radix),
                      let scalar = UnicodeScalar(val) else {
                    continue
                }
                s.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return s
    }

    private static func cleanWhitespace(_ text: String) -> String {
        text.split { $0.isWhitespace }.joined(separator: " ")
    }

    private static func numericDouble(_ anyValue: Any?) -> Double? {
        if let n = anyValue as? NSNumber {
            return n.doubleValue
        }
        if let d = anyValue as? Double {
            return d
        }
        if let i = anyValue as? Int {
            return Double(i)
        }
        return nil
    }
}

private final class YtDlpRunState: @unchecked Sendable {
    private let stateLock = NSLock()
    private let ioLock = NSLock()
    private var buffer = Data()
    private var continuation: CheckedContinuation<String?, Never>?
    private var exited = false
    private var terminationStatus: Int32 = -1
    private var eofReached = false
    private var finished = false
    private var handleClosed = false
    private var timeoutWork: DispatchWorkItem?
    private var killWork: DispatchWorkItem?
    private var pid: pid_t = 0
    private let readHandle: FileHandle

    init(readHandle: FileHandle, continuation: CheckedContinuation<String?, Never>) {
        self.readHandle = readHandle
        self.continuation = continuation
    }

    func setPID(_ pid: pid_t) {
        stateLock.withLock { self.pid = pid }
    }

    func setTimeoutWork(_ work: DispatchWorkItem) {
        let alreadyFinished = stateLock.withLock {
            if finished { return true }
            timeoutWork = work
            return false
        }
        if alreadyFinished { work.cancel() }
    }

    func readChunkIfOpen(_ read: () -> Data) -> Data? {
        ioLock.withLock {
            guard !handleClosed else { return nil }
            return read()
        }
    }

    func absorb(_ data: Data) {
        if data.isEmpty {
            let resume = stateLock.withLock { () -> (CheckedContinuation<String?, Never>, String?)? in
                eofReached = true
                return evaluateCompletionLocked()
            }
            if let (cont, result) = resume {
                cleanupHandles()
                cont.resume(returning: result)
            }
            return
        }
        stateLock.withLock {
            guard !finished else { return }
            buffer.append(data)
        }
    }

    func markExited(status: Int32) {
        let resume = stateLock.withLock { () -> (CheckedContinuation<String?, Never>, String?)? in
            exited = true
            terminationStatus = status
            return evaluateCompletionLocked()
        }
        if let (cont, result) = resume {
            cleanupHandles()
            cont.resume(returning: result)
        }
    }

    func failOrTimeout(sendSignals: Bool) {
        let snapshot = stateLock.withLock { () -> (CheckedContinuation<String?, Never>?, pid_t, Bool) in
            guard !finished else { return (nil, 0, false) }
            finished = true
            timeoutWork?.cancel()
            timeoutWork = nil
            let cont = continuation
            continuation = nil
            let shouldKill = sendSignals && !exited && pid > 0
            return (cont, pid, shouldKill)
        }
        cleanupHandles()
        if snapshot.2 {
            let targetPID = snapshot.1
            kill(targetPID, SIGTERM)
            let killItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let stillRunning = self.stateLock.withLock { !self.exited && self.pid == targetPID }
                if stillRunning {
                    kill(targetPID, SIGKILL)
                }
            }
            let shouldScheduleKill = stateLock.withLock { () -> Bool in
                guard !exited else { return false }
                killWork = killItem
                return true
            }
            if shouldScheduleKill {
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + 0.5,
                    execute: killItem
                )
            }
        }
        snapshot.0?.resume(returning: nil)
    }

    private func evaluateCompletionLocked() -> (CheckedContinuation<String?, Never>, String?)? {
        guard !finished, exited, eofReached else { return nil }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        killWork?.cancel()
        killWork = nil
        guard let cont = continuation else { return nil }
        continuation = nil
        if terminationStatus == 0,
           let text = String(data: buffer, encoding: .utf8),
           !text.isEmpty {
            return (cont, text)
        }
        return (cont, nil)
    }

    private func cleanupHandles() {
        ioLock.withLock {
            guard !handleClosed else { return }
            handleClosed = true
            readHandle.readabilityHandler = nil
            try? readHandle.close()
        }
    }
}
