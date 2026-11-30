import Foundation

/// A new-chat deep link payload (`szcast://chat?input=...&prompt=...&assistant=...&model=...&files=...`).
struct DeepLinkChatInput: Equatable, Sendable {
    var input: String?
    var prompt: String?
    var assistant: String?
    var model: String?
    var files: [String]
    var workDirectory: String?

    init(
        input: String? = nil,
        prompt: String? = nil,
        assistant: String? = nil,
        model: String? = nil,
        files: [String] = [],
        workDirectory: String? = nil
    ) {
        self.input = input
        self.prompt = prompt
        self.assistant = assistant
        self.model = model
        self.files = files
        self.workDirectory = workDirectory
    }

    init?(queryItems: [URLQueryItem]) {
        var parsed = DeepLinkChatInput()
        for item in queryItems {
            guard let value = item.value, !value.isEmpty else { continue }
            guard value.utf8.count <= DeepLinkInput.maximumParameterBytes else { return nil }
            switch item.name.lowercased() {
            case "input", "fallbacktext", "text":
                parsed.input = value
            case "prompt":
                parsed.prompt = value
            case "assistant", "preset":
                parsed.assistant = value
            case "model":
                parsed.model = value
            case "files":
                guard let decodedFiles = Self.parseFiles(value) else { return nil }
                parsed.files.append(contentsOf: decodedFiles)
            case "workdir", "directory", "cwd":
                parsed.workDirectory = value
            default:
                continue
            }
        }
        self = parsed
    }

    var isEmpty: Bool {
        input == nil && prompt == nil && assistant == nil && model == nil
            && files.isEmpty && workDirectory == nil
    }

    var summary: String {
        var parts: [String] = []
        if let assistant { parts.append("assistant: \(assistant)") }
        if let prompt { parts.append("prompt: \(prompt)") }
        if let model { parts.append("model: \(model)") }
        if !files.isEmpty { parts.append("\(files.count) file(s)") }
        if let workDirectory { parts.append("dir: \(workDirectory)") }
        if let input { parts.append(input) }
        let full = parts.joined(separator: " · ")
        return full.count > 160 ? String(full.prefix(160)) + "…" : full
    }

    var consentKey: String {
        guard !isEmpty else { return DeepLink.chatHost }
        let items = percentEncodedQueryItems.map { "\($0.name)=\($0.value ?? "")" }
        return DeepLink.chatHost + "?" + items.joined(separator: "&")
    }

    var percentEncodedQueryItems: [URLQueryItem] {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let filesJSON: String? = files.isEmpty ? nil : (
            (try? JSONEncoder().encode(files)).flatMap { String(data: $0, encoding: .utf8) }
        )
        let values: [(String, String?)] = [
            ("input", input),
            ("prompt", prompt),
            ("assistant", assistant),
            ("model", model),
            ("files", filesJSON),
            ("workdir", workDirectory)
        ]
        return values.compactMap { name, value in
            value.flatMap { $0.addingPercentEncoding(withAllowedCharacters: unreserved) }
                .map { URLQueryItem(name: name, value: $0) }
        }
    }

    private static func parseFiles(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8),
                  let array = try? JSONDecoder().decode([String].self, from: data)
            else { return nil }
            return array.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return trimmed
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// A built-in `szcast://` link; an extension link never parses as one. See deeplinks.md.
enum DeepLink: Equatable, Sendable {
    case launcher(fallbackText: String?)
    /// `<kind>/<id>` for the launcher row `<kind>:<id>`, run as its shortcut would be.
    case entry(HotKeyAction, DeepLinkInput)
    case settings(slug: String)
    /// A note by its file name, which is all a note is known by.
    case note(name: String)
    case chat(id: UUID)
    case newChat(DeepLinkChatInput)
    case windowSize(CustomWindowSize)

    /// Extension links own this host, so built-in parsing must never claim it.
    static let extensionsHost = "extensions"
    static let searchHost = "search"
    static let windowSizeHost = "window-size"
    static let chatHost = "chat"
    private static let noteHost = "note"

    init?(url: URL, scheme: String) {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let path = String(url.path(percentEncoded: false).dropFirst())
        if host == Self.chatHost, path.isEmpty {
            guard let chatInput = DeepLinkChatInput(queryItems: items) else { return nil }
            self = .newChat(chatInput)
            return
        }
        guard let input = DeepLinkInput(queryItems: items),
            let link = Self.link(host: host, path: path, input: input)
        else { return nil }
        self = link
    }

    /// Nil for a row no link can run, so a copied link always resolves.
    static func url(forEntryID entryID: String, scheme: String, input: DeepLinkInput = .none) -> URL? {
        guard HotKeyAction(entryID: entryID) != nil,
            let colon = entryID.firstIndex(of: ":")
        else { return nil }
        return url(
            scheme: scheme, host: String(entryID[..<colon]),
            path: String(entryID[entryID.index(after: colon)...]), input: input)
    }

    static func url(forNote name: String, scheme: String) -> URL? {
        url(scheme: scheme, host: noteHost, path: name, input: .none)
    }

    static func url(forChat id: UUID, scheme: String) -> URL? {
        url(scheme: scheme, host: chatHost, path: id.uuidString.lowercased(), input: .none)
    }

    private static func url(scheme: String, host: String, path: String, input: DeepLinkInput) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + path
        let items = input.percentEncodedQueryItems
        if !items.isEmpty { components.percentEncodedQueryItems = items }
        return components.url
    }

    private static func link(host: String, path: String, input: DeepLinkInput) -> DeepLink? {
        switch (host, path.isEmpty) {
        case ("", true), (searchHost, true):
            return .launcher(fallbackText: input.fallbackText)
        case ("settings", false):
            return path.contains("/") ? nil : .settings(slug: path.lowercased())
        case (noteHost, false):
            return path.contains("/") || path == "." || path == ".." ? nil : .note(name: path)
        case (chatHost, false):
            return UUID(uuidString: path).map { .chat(id: $0) }
        case (windowSizeHost, true):
            guard case .named(let fields)? = input.arguments else { return nil }
            return CustomWindowSize(linkFields: fields).map { .windowSize($0) }
        case (extensionsHost, _), (_, true):
            return nil
        default:
            return HotKeyAction(entryID: host + ":" + path).map { .entry($0, input) }
        }
    }
}
