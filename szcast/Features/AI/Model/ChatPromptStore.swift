import Foundation
import Observation

@Observable
@MainActor
final class ChatPromptStore {
    private(set) var prompts: [ChatPrompt] = []

    private let fileURL: URL
    private var isAvailable: Bool

    private static let folder = "szcast"
    private static let fileName = "chat-prompts.json"

    init(fileURL: URL? = nil, seedBuiltIns: Bool = true) {
        if let fileURL {
            self.fileURL = fileURL
            isAvailable = true
        } else if let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first {
            self.fileURL = appSupport
                .appendingPathComponent(Self.folder, isDirectory: true)
                .appendingPathComponent(Self.fileName, isDirectory: false)
            isAvailable = true
        } else {
            self.fileURL = URL(fileURLWithPath: "/dev/null")
            isAvailable = false
        }
        if seedBuiltIns {
            prompts = ChatPrompt.starterPrompts.sorted(by: ChatPrompt.precedes)
        }
    }

    func load() {
        guard isAvailable else {
            prompts = ChatPrompt.starterPrompts.sorted(by: ChatPrompt.precedes)
            return
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            prompts = ChatPrompt.starterPrompts.sorted(by: ChatPrompt.precedes)
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([ChatPrompt].self, from: data)
        else {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(Int(Date().timeIntervalSince1970))")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
            isAvailable = false
            prompts = ChatPrompt.starterPrompts.sorted(by: ChatPrompt.precedes)
            return
        }
        prompts = Self.mergedWithBuiltIns(saved).sorted(by: ChatPrompt.precedes)
    }

    func prompt(id: UUID) -> ChatPrompt? {
        prompts.first { $0.id == id }
    }

    func prompt(matching query: String) -> ChatPrompt? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let uuid = UUID(uuidString: trimmed), let exact = prompt(id: uuid) {
            return exact
        }
        let lowered = trimmed.lowercased()
        let slugQuery = ChatPrompt.normalizedSlug(trimmed)
        return prompts.first { $0.slug.lowercased() == lowered }
            ?? prompts.first { $0.slug == slugQuery }
            ?? prompts.first { $0.name.lowercased() == lowered }
    }

    @discardableResult
    func add(_ draft: ChatPrompt) throws(ChatPromptError) -> ChatPrompt {
        let value = try Self.validated(draft)
        try commit(prompts + [value])
        return value
    }

    func update(_ draft: ChatPrompt) throws(ChatPromptError) {
        guard let index = prompts.firstIndex(where: { $0.id == draft.id }) else { return }
        var updated = prompts
        updated[index] = try Self.validated(draft)
        try commit(updated)
    }

    @discardableResult
    func remove(id: UUID) throws(ChatPromptError) -> ChatPrompt? {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return nil }
        var updated = prompts
        let removed = updated.remove(at: index)
        try commit(updated)
        return removed
    }

    func resetBuiltIns() throws(ChatPromptError) {
        let builtInIDs = Set(ChatPrompt.starterPrompts.map(\.id))
        let custom = prompts.filter { !builtInIDs.contains($0.id) && !$0.isBuiltIn }
        try commit(ChatPrompt.starterPrompts + custom)
    }

    private static func mergedWithBuiltIns(_ saved: [ChatPrompt]) -> [ChatPrompt] {
        var byID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        for starter in ChatPrompt.starterPrompts where byID[starter.id] == nil {
            byID[starter.id] = starter
        }
        return Array(byID.values)
    }

    private static func validated(_ draft: ChatPrompt) throws(ChatPromptError) -> ChatPrompt {
        var value = draft
        value.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slugText = draft.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        value.slug = ChatPrompt.normalizedSlug(slugText.isEmpty ? value.name : slugText)
        let symbol = draft.iconSymbol?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        value.iconSymbol = symbol.isEmpty ? nil : symbol
        value.body = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw .emptyName }
        guard !value.name.contains("\0") else { throw .invalidCharacter }
        guard !value.body.isEmpty else { throw .emptyBody }
        return value
    }

    private func commit(_ updated: [ChatPrompt]) throws(ChatPromptError) {
        guard isAvailable else { throw .storageUnavailable }
        let ordered = updated.sorted(by: ChatPrompt.precedes)
        guard ordered != prompts else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? encoder.encode(ordered),
              (try? data.write(to: fileURL, options: .atomic)) != nil
        else { throw .storageUnavailable }
        prompts = ordered
    }
}
