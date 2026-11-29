import Foundation

@main
struct NotetakerTest {
    @MainActor
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("szcast-notetaker-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Template store built-ins + custom persistence.
        let templateURL = root.appendingPathComponent("templates.json")
        let store = MeetingTemplateStore(storageURL: templateURL)
        guard store.allTemplates.count >= 7,
              store.template(id: "one-on-one").name == "1-on-1 Check-in",
              store.template(id: "missing-id").id == "default"
        else {
            fatalError("Built-in template lookup failed")
        }

        let custom = MeetingNoteTemplate(
            id: "custom-sync",
            name: "Weekly Architecture",
            icon: "hammer",
            summary: "Systems decisions",
            sections: ["Context", "Trade-offs", "Decisions"],
            guidance: "Capture benchmarks.",
            isBuiltIn: false
        )
        store.saveCustom(custom)
        let reloadedTemplates = MeetingTemplateStore(storageURL: templateURL)
        guard reloadedTemplates.template(id: "custom-sync").name == "Weekly Architecture" else {
            fatalError("Custom template failed to persist across reload")
        }
        reloadedTemplates.deleteCustom(id: "custom-sync")
        guard reloadedTemplates.template(id: "custom-sync").id == "default" else {
            fatalError("Custom template deletion failed")
        }

        // 2. TranscriptRecord new fields + SQLite storage + FTS5 across My Thoughts.
        let dbURL = root.appendingPathComponent("transcripts.sqlite3")
        let audioDir = root.appendingPathComponent("audio", isDirectory: true)
        let transcriptStore = TranscriptStore(databaseURL: dbURL, audioDirectory: audioDir)
        let record = TranscriptRecord(
            kind: .meeting,
            title: "Q4 Pricing Sync",
            duration: 900,
            text: "Me: We should lock annual pricing.\nOthers: Agreed on $99 tier.",
            summary: "Aligned on annual billing tier.",
            userNotes: "Follow up with finance on enterprise rebate",
            templateID: "discovery",
            actionItems: ["Send pricing sheet", "Schedule finance review"],
            completedActionIndices: [0],
            decisions: ["Launch $99 annual tier"],
            openQuestions: ["What about EU VAT handling?"],
            segments: [
                TranscriptSegment(speaker: "Me", text: "We should lock annual pricing.", start: 0, end: 5),
                TranscriptSegment(speaker: "Others", text: "Agreed on $99 tier.", start: 6, end: 11)
            ]
        )
        guard transcriptStore.upsert(record) else {
            fatalError("Failed to upsert Notetaker record")
        }

        let reopenedStore = TranscriptStore(databaseURL: dbURL, audioDirectory: audioDir)
        guard let fetched = reopenedStore.record(id: record.id),
              fetched.userNotes == "Follow up with finance on enterprise rebate",
              fetched.templateID == "discovery",
              fetched.completedActionIndices == [0],
              fetched.openQuestions == ["What about EU VAT handling?"]
        else {
            fatalError("TranscriptStore failed to persist extended Notetaker fields")
        }

        // Cross-meeting search must match words inside userNotes ("rebate").
        let acrossHits = reopenedStore.searchAcrossMeetings(query: "rebate")
        guard acrossHits.contains(where: { $0.id == record.id }) else {
            fatalError("Cross-meeting search missed userNotes content")
        }

        // Dictation clips must NEVER appear in Notetaker queries or kinds.
        let dictationRecord = TranscriptRecord(
            kind: .dictation,
            title: "Quick Dictation Snippet",
            duration: 12,
            text: "This is a casual dictation message with rebate keyword",
            userNotes: "rebate dictation note"
        )
        guard reopenedStore.upsert(dictationRecord) else {
            fatalError("Failed to insert dictation record for exclusion check")
        }
        let nonDictation = reopenedStore.allNonDictation()
        let filteredAcross = reopenedStore.searchAcrossMeetings(query: "rebate")
        guard !nonDictation.contains(where: { $0.id == dictationRecord.id }),
              !filteredAcross.contains(where: { $0.id == dictationRecord.id }),
              !TranscriptRecordKind.notetakerCases.contains(.dictation)
        else {
            fatalError("Dictation records leaked into Notetaker query or kinds")
        }

        // 3. Markdown export preserves My Thoughts, checked action items, and Open Questions.
        let markdown = TranscriptExporter.renderMarkdown(fetched)
        guard markdown.contains("## My Thoughts"),
              markdown.contains("enterprise rebate"),
              markdown.contains("- [x] Send pricing sheet"),
              markdown.contains("- [ ] Schedule finance review"),
              markdown.contains("## Open Questions"),
              markdown.contains("EU VAT handling")
        else {
            fatalError("Markdown export missing Notetaker fields: \(markdown)")
        }

        // 4. Backward-compatible Codable decode for legacy JSON without new fields.
        let legacyJSON = """
            {
              "id": "\(UUID().uuidString)",
              "kind": "meeting",
              "title": "Legacy Note",
              "createdAt": 0,
              "duration": 60,
              "text": "Hello world",
              "rawText": "Hello world",
              "summary": "Summary",
              "actionItems": ["Do X"],
              "decisions": ["Picked Y"],
              "segments": [],
              "wordCount": 2,
              "updatedAt": 0
            }
            """
        let legacyDecoded = try JSONDecoder().decode(TranscriptRecord.self, from: Data(legacyJSON.utf8))
        guard legacyDecoded.userNotes.isEmpty,
              legacyDecoded.completedActionIndices.isEmpty,
              legacyDecoded.openQuestions.isEmpty
        else {
            fatalError("Legacy TranscriptRecord JSON decode failed")
        }

        print("Notetaker models, template persistence, SQLite & export tests passed")
    }
}
