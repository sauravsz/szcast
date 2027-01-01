import Foundation

@main
struct NotetakerMarkdownTest {
    static func main() {
        testLegacyStructuredOutput()
        testLegacyDisplayNormalization()
        testInlineFormattingAndNoLeaks()
        testCodeBlocksQuotesTablesLinksAndRules()
        testNestedListsAndCheckboxes()
        testOwnerAndBodySplitting()
        testPlainTextPreview()
        testTimestampsAndWordCount()
        print("notetaker-markdown-test passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fatalError("FAIL: \(message)")
        }
    }

    private static func testLegacyStructuredOutput() {
        let raw = """
            ```markdown
            **TITLE:** Q1 Product Roadmap Sync
            **SUMMARY**
            - **Overview**
              - *Current pain points*: Slow onboarding and raw markdown output.
              - Team agreed to ship Notetaker Markdown rendering first.
            - **Next Steps**
              - Focus on dark and light parity.
            **ACTION ITEMS:**
            - [ ] **Saurav**: Audit rendering inside Settings
            - [x] **Maya**: Share design references
            - None
            **DECISIONS:**
            - Keep Notetaker inside Settings > Dictation & AI
            - N/A
            **OPEN QUESTIONS:**
            - Should rich text copy include HTML fallback?
            ```
            """
        let parsed = NotetakerMarkdownParser.normalizeStructuredOutput(raw, fallbackTitle: "Fallback")
        expect(parsed.title == "Q1 Product Roadmap Sync", "Expected title extraction, got: \(parsed.title)")
        expect(!parsed.summary.contains("**TITLE:**"), "TITLE leaked into summary: \(parsed.summary)")
        expect(!parsed.summary.contains("**SUMMARY**"), "SUMMARY leaked into summary: \(parsed.summary)")
        expect(parsed.summary.contains("### Overview"), "Expected promoted Overview heading: \(parsed.summary)")
        expect(
            parsed.summary.contains("- *Current pain points*: Slow onboarding"),
            "Expected dedented bullet with italic intact: \(parsed.summary)"
        )
        expect(parsed.summary.contains("### Next Steps"), "Expected promoted Next Steps heading: \(parsed.summary)")
        expect(parsed.actionItems.count == 2, "Expected 2 action items (None dropped), got: \(parsed.actionItems)")
        expect(parsed.actionItems[0] == "**Saurav**: Audit rendering inside Settings", "Action 0 mismatch")
        expect(parsed.decisions == ["Keep Notetaker inside Settings > Dictation & AI"], "Decisions mismatch")
        expect(
            parsed.openQuestions == ["Should rich text copy include HTML fallback?"],
            "Open questions mismatch"
        )
    }

    private static func testLegacyDisplayNormalization() {
        let legacy = """
            **TITLE:** Meeting — 1 Jan 2027 at 3:42 PM
            **SUMMARY**
            - **Overview**
              - *Current pain points*: Manual follow-up emails take too long.
            **Risk Factors:**
            • First bullet from legacy note
            ◦ Nested bullet item
            """
        let normalized = NotetakerMarkdownParser.normalizeForDisplay(legacy)
        expect(!normalized.contains("**TITLE:**"), "Legacy TITLE leaked: \(normalized)")
        expect(!normalized.contains("**SUMMARY**"), "Legacy SUMMARY leaked: \(normalized)")
        expect(normalized.contains("### Overview"), "Expected ### Overview: \(normalized)")
        expect(normalized.contains("## Risk Factors"), "Expected ## Risk Factors: \(normalized)")
        expect(normalized.contains("- First bullet from legacy note"), "Unicode bullet not converted: \(normalized)")
        expect(normalized.contains("- Nested bullet item"), "Unicode sub-bullet not converted: \(normalized)")

        // Bold paragraph with trailing prose must NOT be promoted into a heading.
        let boldNote = "**Note**: Shipping remains on schedule for Friday."
        let boldNorm = NotetakerMarkdownParser.normalizeForDisplay(boldNote)
        expect(!boldNorm.hasPrefix("#"), "Bold lead-in paragraph should not become heading: \(boldNorm)")
    }

    private static func testInlineFormattingAndNoLeaks() {
        let italicLine = "*Current pain points*: Needs polish"
        let italicAttr = NotetakerMarkdownParser.inlineAttributedString(italicLine)
        expect(String(italicAttr.characters) == "Current pain points: Needs polish", "Raw * leaked in italic")
        let hasItalic = italicAttr.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true }
        expect(hasItalic, "Expected italic presentation intent")

        let mixed = "**Owner**: Use `MarkdownBlock.parse` and *verify* ~~old~~ output"
        let mixedAttr = NotetakerMarkdownParser.inlineAttributedString(mixed)
        let mixedPlain = String(mixedAttr.characters)
        expect(!mixedPlain.contains("**") && !mixedPlain.contains("`") && !mixedPlain.contains("*"),
               "Raw markdown syntax leaked: \(mixedPlain)")
        expect(mixedAttr.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true },
               "Expected bold run")
        expect(mixedAttr.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true },
               "Expected code run")
        expect(mixedAttr.runs.contains { $0.inlinePresentationIntent?.contains(.strikethrough) == true },
               "Expected strikethrough run")

        // Unpaired/padded emphasis must NOT leave raw asterisks.
        let brokenBold = "Broken **unclosed bold phrase"
        let brokenBoldAttr = NotetakerMarkdownParser.inlineAttributedString(brokenBold)
        expect(!String(brokenBoldAttr.characters).contains("*"), "Unclosed ** leaked: \(brokenBoldAttr)")

        let brokenItalic = "Broken *unclosed italic phrase"
        let brokenItalicAttr = NotetakerMarkdownParser.inlineAttributedString(brokenItalic)
        expect(!String(brokenItalicAttr.characters).contains("*"), "Unclosed * leaked: \(brokenItalicAttr)")

        let padded = "Check **padded bold ** value"
        let paddedAttr = NotetakerMarkdownParser.inlineAttributedString(padded)
        expect(String(paddedAttr.characters) == "Check padded bold value",
               "Padded bold leaked: \(String(paddedAttr.characters))")

        // Code spans and snake_case identifiers stay untouched.
        let code = "Call `my_func(a * b)` with snake_case_value"
        let codeAttr = NotetakerMarkdownParser.inlineAttributedString(code)
        expect(String(codeAttr.characters) == "Call my_func(a * b) with snake_case_value",
               "Code/snake_case altered: \(String(codeAttr.characters))")
    }

    private static func testCodeBlocksQuotesTablesLinksAndRules() {
        let doc = """
            ## Architecture
            > Keep **Model/** free of AppKit imports.

            ```swift
            let count = 2 * 3
            ```

            | Item | Status |
            | :--- | ---: |
            | Parser | **Done** |

            ---

            See [Docs](https://example.com/docs_v2) or [Bad](file:///etc/passwd).
            """
        let normalized = NotetakerMarkdownParser.normalizeForDisplay(doc)
        expect(normalized.contains("let count = 2 * 3"), "Fenced code body modified: \(normalized)")
        expect(normalized.contains("> Keep **Model/** free of AppKit imports."), "Quote broken: \(normalized)")
        expect(normalized.contains("| :--- | ---: |"), "Table delimiter broken: \(normalized)")
        expect(normalized.contains("---"), "Horizontal rule missing: \(normalized)")

        let safeLink = NotetakerMarkdownParser.inlineAttributedString("[Docs](https://example.com/docs_v2)")
        expect(safeLink.runs.contains { $0.link?.scheme == "https" }, "Expected safe https link")

        let unsafeLink = NotetakerMarkdownParser.inlineAttributedString("[Bad](file:///etc/passwd)")
        expect(!unsafeLink.runs.contains { $0.link != nil }, "Unsafe file:// link was not stripped")
    }

    private static func testNestedListsAndCheckboxes() {
        let md = """
            - Parent item
              - Nested detail
            1. First step
            2. Second step
            - [ ] Open task
            - [x] Done task
            """
        let normalized = NotetakerMarkdownParser.normalizeForDisplay(md)
        expect(normalized.contains("  - Nested detail"), "Nested list indentation lost: \(normalized)")
        expect(normalized.contains("1. First step"), "Numbered list lost")
        expect(normalized.contains("- [ ] Open task"), "Open checkbox lost")
        expect(normalized.contains("- [x] Done task"), "Done checkbox lost")
    }

    private static func testOwnerAndBodySplitting() {
        let a = NotetakerMarkdownParser.splitOwnerAndBody("**Alice**: Send pricing sheet")
        expect(a.owner == "Alice" && a.body == "Send pricing sheet", "Bold owner split failed: \(a)")

        let b = NotetakerMarkdownParser.splitOwnerAndBody("**Bob Smith:** Review contract")
        expect(b.owner == "Bob Smith" && b.body == "Review contract", "Colon-inside-bold split failed: \(b)")

        let c = NotetakerMarkdownParser.splitOwnerAndBody("Maya: Update roadmap")
        expect(c.owner == "Maya" && c.body == "Update roadmap", "Plain owner split failed: \(c)")

        let d = NotetakerMarkdownParser.splitOwnerAndBody("https://example.com/plan is ready")
        expect(d.owner == nil, "URL falsely parsed as owner: \(d)")
    }

    private static func testPlainTextPreview() {
        let raw = """
            **TITLE:** Design Review
            **SUMMARY**
            - **Overview**
              - *Current pain points*: **Markdown** rendered with raw `asterisks` — see [spec](https://example.com).
            """
        let preview = NotetakerMarkdownParser.plainTextPreview(raw, maxLength: 140)
        expect(!preview.contains("**") && !preview.contains("*") && !preview.contains("`") && !preview.contains("#"),
               "Preview leaked markdown syntax: \(preview)")
        expect(preview.contains("Overview"), "Preview missing Overview: \(preview)")
        expect(preview.contains("spec"), "Preview missing link label: \(preview)")
        expect(!preview.contains("https://example.com"), "Preview leaked link URL: \(preview)")
    }

    private static func testTimestampsAndWordCount() {
        let text = "Discussed pricing at [01:23], revisited at [12:45], duplicate [01:23], wrap at [1:02:03]."
        let stamps = NotetakerMarkdownParser.extractTimestamps(from: text)
        expect(stamps == ["01:23", "12:45", "1:02:03"], "Timestamp extraction mismatch: \(stamps)")
        expect(NotetakerMarkdownParser.wordCount("One  two\nthree\tfour") == 4, "Word count mismatch")
    }
}
