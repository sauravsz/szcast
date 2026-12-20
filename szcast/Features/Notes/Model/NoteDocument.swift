import Foundation

struct NoteID: RawRepresentable, Hashable, Sendable {
    let rawValue: String
}

struct NoteSummary: Identifiable, Sendable, Equatable {
    let id: NoteID
    let title: String
    /// Stands in for `title` while the note is still unnamed; nil once the user names it.
    let firstLine: String?
    let modifiedAt: Date

    var displayTitle: String { firstLine ?? NoteTitle.displayName(title) }
}

struct NoteSearchResult: Identifiable, Sendable, Equatable {
    var id: NoteID { summary.id }
    let summary: NoteSummary
    let score: Int
}

struct NoteDocument: Sendable, Equatable {
    let id: NoteID
    let source: String
}

/// Content digest of a note file on disk (SHA-256), distinguishing edits even when size and mtime match.
struct NoteRevision: Hashable, Sendable {
    let sha256: Data

    init(sha256: Data) {
        self.sha256 = sha256
    }
}

/// Unresolved mismatch between the active local draft and the file on disk.
struct NoteSaveConflict: Sendable, Equatable {
    let id: NoteID
    /// `nil` when the file was removed on disk while the local draft was dirty.
    let externalRevision: NoteRevision?
    /// Decoded UTF-8 contents of the external version, when present and valid UTF-8.
    let externalSource: String?

    var isExternallyDeleted: Bool { externalRevision == nil }
}

struct NoteEditorInput: Sendable, Equatable {
    let id: NoteID
    let source: String
    let epoch: Int
}
