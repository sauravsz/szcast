import Foundation
#if canImport(SzcastCalcCore)
import SzcastCalcCore
#endif

/// One past calculation, recorded when the user copies an answer.
struct CalcHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let expression: String
    let result: String
    let copyText: String
    let createdAt: Date
}

extension CalcHistoryEntry {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        expression = try values.decode(String.self, forKey: .expression)
        result = try values.decode(String.self, forKey: .result)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        // Older history files stored only the formatted answer.
        copyText = try values.decodeIfPresent(String.self, forKey: .copyText)
            ?? result.replacingOccurrences(of: ",", with: "")
    }
}

/// A capped JSON file beside `ClipboardStore` so `brew uninstall --zap` gets it too.
@MainActor
@Observable
final class CalculatorHistoryStore {
    private static let cap = 200

    private let fileURL: URL

    private(set) var entries: [CalcHistoryEntry]  // newest first

    private struct SearchKey: Equatable {
        let query: String
        let revision: Int
    }

    /// Repeated renders (arrow-key nav) reuse the filter instead of re-scanning every entry.
    @ObservationIgnored private var searchMemo = Memo<SearchKey, [CalcHistoryEntry]>()
    /// Bumped on every persisted mutation, so the key above names the entries it filtered.
    private var revision = 0

    init(directory: URL? = nil) {
        fileURL = (directory ?? AppPaths.applicationSupport()).appendingPathComponent("calculator-history.json")

        if let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode([CalcHistoryEntry].self, from: data)
        {
            entries = decoded
        } else {
            entries = []
        }
    }

    func record(_ answer: CalcResult) -> CalcHistoryEntry? {
        guard case .value(let display, let copyText) = answer.payload else { return nil }
        if let latest = entries.first, latest.expression == answer.expression,
            latest.result == display, latest.copyText == copyText
        {
            return latest
        }
        let entry = CalcHistoryEntry(
            id: UUID(), expression: answer.expression, result: display, copyText: copyText, createdAt: Date())
        entries.insert(entry, at: 0)
        if entries.count > Self.cap { entries.removeLast(entries.count - Self.cap) }
        persist()
        return entry
    }

    func remove(_ entry: CalcHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        persist()
    }

    func clearAll() {
        entries = []
        persist()
    }

    func replace(_ imported: [CalcHistoryEntry]) {
        entries = Array(imported.sorted { $0.createdAt > $1.createdAt }.prefix(Self.cap))
        persist()
    }

    func search(_ query: String) -> [CalcHistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries }
        return searchMemo.value(for: SearchKey(query: q, revision: revision)) {
            entries.filter {
                $0.expression.localizedCaseInsensitiveContains(q)
                    || $0.result.localizedCaseInsensitiveContains(q)
                    || $0.copyText.localizedCaseInsensitiveContains(q)
            }
        }
    }

    private func persist() {
        revision &+= 1
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
