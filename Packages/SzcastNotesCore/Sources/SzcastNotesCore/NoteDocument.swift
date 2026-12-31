import Foundation

public struct NoteID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct NoteSummary: Identifiable, Sendable, Equatable {
    public let id: NoteID
    public let title: String
    /// Stands in for `title` while the note is still unnamed; nil once the user names it.
    public let firstLine: String?
    public let modifiedAt: Date

    public init(id: NoteID, title: String, firstLine: String?, modifiedAt: Date) {
        self.id = id
        self.title = title
        self.firstLine = firstLine
        self.modifiedAt = modifiedAt
    }

    public var displayTitle: String { firstLine ?? NoteTitle.displayName(title) }
}

public struct NoteSearchResult: Identifiable, Sendable, Equatable {
    public var id: NoteID { summary.id }
    public let summary: NoteSummary
    public let score: Int

    public init(summary: NoteSummary, score: Int) {
        self.summary = summary
        self.score = score
    }
}

public struct NoteDocument: Sendable, Equatable {
    public let id: NoteID
    public let source: String

    public init(id: NoteID, source: String) {
        self.id = id
        self.source = source
    }
}

/// Content digest of a note file on disk (SHA-256), distinguishing edits even when size and mtime match.
public struct NoteRevision: Hashable, Sendable {
    public let sha256: Data

    public init(sha256: Data) {
        self.sha256 = sha256
    }
}

/// Unresolved mismatch between the active local draft and the file on disk.
public struct NoteSaveConflict: Sendable, Equatable {
    public let id: NoteID
    /// `nil` when the file was removed on disk while the local draft was dirty.
    public let externalRevision: NoteRevision?
    /// Decoded UTF-8 contents of the external version, when present and valid UTF-8.
    public let externalSource: String?

    public init(id: NoteID, externalRevision: NoteRevision?, externalSource: String?) {
        self.id = id
        self.externalRevision = externalRevision
        self.externalSource = externalSource
    }

    public var isExternallyDeleted: Bool { externalRevision == nil }
}

public struct NoteEditorInput: Sendable, Equatable {
    public let id: NoteID
    public let source: String
    public let epoch: Int

    public init(id: NoteID, source: String, epoch: Int) {
        self.id = id
        self.source = source
        self.epoch = epoch
    }
}
