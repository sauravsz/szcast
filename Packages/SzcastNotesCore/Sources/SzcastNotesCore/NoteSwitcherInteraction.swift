import Foundation

public struct NoteSwitcherRenameState: Sendable, Equatable {
    public private(set) var id: NoteID?
    public private(set) var draft = ""

    public init() {}

    public var isActive: Bool { id != nil }

    public mutating func begin(id: NoteID, title: String) {
        self.id = id
        draft = title
    }

    public mutating func updateDraft(_ updated: String) {
        guard isActive else { return }
        draft = updated
    }

    public mutating func cancel() {
        id = nil
        draft = ""
    }

    public mutating func commit() -> (id: NoteID, title: String)? {
        guard let id else { return nil }
        let committed = (id, draft)
        cancel()
        return committed
    }
}

public enum NoteSwitcherSelection {
    public static func replacement(
        afterRemoving removed: NoteID,
        from orderedIDs: [NoteID],
        fallback: NoteID?
    ) -> NoteID? {
        guard let removedIndex = orderedIDs.firstIndex(of: removed) else { return fallback }
        let remaining = orderedIDs.filter { $0 != removed }
        if remaining.indices.contains(removedIndex) { return remaining[removedIndex] }
        return remaining.last ?? fallback
    }
}
