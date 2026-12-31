import CoreGraphics
import Foundation
import SzcastNotesCore
import Testing

@Suite("SzcastNotesCore")
struct NotesCoreTests {
    @Test("Word count handles empty, Markdown syntax, Unicode, and unspaced scripts")
    func wordCount() async {
        #expect(await NoteWordCount.count(in: "") == 0)
        #expect(await NoteWordCount.count(in: "  \n\t \n") == 0)
        #expect(await NoteWordCount.count(in: "# Plan\n- **bold** and _italic_ — don't stop.\n- [ ] task") == 7)
        #expect(await NoteWordCount.count(in: "café naïve 42 3.14") == 4)
        #expect(await NoteWordCount.count(in: "我今天去商店买东西") > 1)
    }

    @Test("Derived titles distinguish unnamed notes and strip Markdown syntax")
    func derivedTitles() {
        #expect(NoteTitle.displayName("Untitled 12") == String(localized: "Untitled") + " 12")
        #expect(NoteTitle.displayName("Untitled notes") == "Untitled notes")
        #expect(NoteTitle.displayName("Plan") == "Plan")
        #expect(NoteTitle.isUnnamed("Untitled") && NoteTitle.isUnnamed("Untitled 12"))
        #expect(!NoteTitle.isUnnamed("Plan") && !NoteTitle.isUnnamed("untitled"))
        #expect(!NoteTitle.isUnnamed("Untitled notes") && !NoteTitle.isUnnamed("Untitled 2b"))

        #expect(NoteTitle.firstLine(of: "#  Groceries \n\nmilk") == "Groceries")
        #expect(NoteTitle.firstLine(of: "- [ ] Groceries\n- [x] milk") == "Groceries")
        #expect(NoteTitle.firstLine(of: "\n \t \n  café snow\nmore") == "café snow")
        #expect(NoteTitle.firstLine(of: "####### seven\n") == "####### seven")
        #expect(NoteTitle.firstLine(of: "#tag") == "#tag")
        #expect(NoteTitle.firstLine(of: "") == nil)
        #expect(NoteTitle.firstLine(of: "\n  \n\t\n") == nil)
        #expect(NoteTitle.firstLine(of: String(repeating: "a", count: 400))?.count == 120)
        #expect(NoteTitle.firstLine(of: "  * errands\n") == "errands")
        #expect(NoteTitle.firstLine(of: "> quoted words") == "quoted words")
        #expect(NoteTitle.firstLine(of: "Buy **milk** now") == "Buy milk now")
        #expect(NoteTitle.firstLine(of: "[Plan](https://a.com) v2") == "Plan v2")
        #expect(NoteTitle.firstLine(of: "---\n```swift\nlet x = 1\n```") == "let x = 1")
    }

    @Test("Switcher rename state and deletion fallback selection")
    func switcherInteraction() {
        let id = NoteID(rawValue: "Project.md")
        var rename = NoteSwitcherRenameState()
        #expect(!rename.isActive)
        rename.begin(id: id, title: "Project")
        #expect(rename.id == id && rename.draft == "Project")
        rename.updateDraft("Project plan")
        let committed = rename.commit()
        #expect(committed?.id == id && committed?.title == "Project plan" && !rename.isActive)
        #expect(rename.commit() == nil)

        let first = NoteID(rawValue: "First.md")
        let second = NoteID(rawValue: "Second.md")
        let third = NoteID(rawValue: "Third.md")
        let fallback = NoteID(rawValue: "Untitled.md")
        #expect(
            NoteSwitcherSelection.replacement(
                afterRemoving: second, from: [first, second, third], fallback: fallback
            ) == third
        )
        #expect(
            NoteSwitcherSelection.replacement(
                afterRemoving: third, from: [first, second, third], fallback: fallback
            ) == second
        )
        #expect(
            NoteSwitcherSelection.replacement(
                afterRemoving: first, from: [first], fallback: fallback
            ) == fallback
        )
    }

    @Test("Window placement preserves insets, origins, and height clamps")
    func windowPlacement() {
        let visible = CGRect(x: 0, y: 50, width: 1440, height: 850)
        let window = CGRect(x: 100, y: 100, width: 440, height: 312)
        #expect(
            NoteWindowPlacement.topRight(window, in: visible, inset: 40)
                == CGRect(x: 960, y: 548, width: 440, height: 312)
        )

        let external = CGRect(x: -1920, y: 30, width: 1880, height: 1020)
        #expect(
            NoteWindowPlacement.topRight(window, in: external, inset: 40)
                == CGRect(x: -520, y: 698, width: 440, height: 312)
        )

        let nearlyFull = CGRect(x: 0, y: 0, width: 1420, height: 830)
        #expect(
            NoteWindowPlacement.topRight(nearlyFull, in: visible, inset: 40)
                == CGRect(x: 0, y: 50, width: 1420, height: 830)
        )

        let highWindow = CGRect(x: 100, y: 500, width: 440, height: 180)
        let heights: ClosedRange<CGFloat> = 180...860
        #expect(
            NoteWindowPlacement.fitting(highWindow, toHeight: 300, within: heights, in: visible)
                == CGRect(x: 100, y: 380, width: 440, height: 300)
        )
        #expect(
            NoteWindowPlacement.fitting(window, toHeight: 500, within: heights, in: visible)
                == CGRect(x: 100, y: 50, width: 440, height: 500)
        )
        #expect(
            NoteWindowPlacement.fitting(highWindow, toHeight: 2000, within: heights, in: visible)
                == CGRect(x: 100, y: 50, width: 440, height: 850)
        )
        #expect(
            NoteWindowPlacement.fitting(window, toHeight: 40, within: heights, in: visible)
                == CGRect(x: 100, y: 232, width: 440, height: 180)
        )
        let externalWindow = CGRect(x: -900, y: 700, width: 500, height: 180)
        #expect(
            NoteWindowPlacement.fitting(externalWindow, toHeight: 300.2, within: heights, in: external)
                == CGRect(x: -900, y: 579, width: 500, height: 301)
        )
    }

    @Test("Markdown parser tiles NSString lines, classifies blocks, and scans inline spans")
    func markdownParser() {
        #expect(NoteMarkdownParser.parse("").lines.map(\.kind) == [.blank])
        for source in ["a\nb\n", "a\r\nb", "\n\n", "x", "a\u{2029}b\rc"] {
            let lines = NoteMarkdownParser.parse(source).lines
            let string = source as NSString
            var location = 0
            for line in lines {
                #expect(line.range == string.lineRange(for: NSRange(location: location, length: 0)))
                location = NSMaxRange(line.range)
            }
            #expect(location == string.length)
        }

        let kinds = NoteMarkdownParser.parse(
            "para\n\n# One\n###### Six\n- a\n* b\n+ c\n1. d\n12) e\n- [ ] f\n- [x] g\n> q\n>> r\n---"
        ).lines.map(\.kind)
        #expect(kinds == [
            .paragraph, .blank, .heading(level: 1), .heading(level: 6), .bullet, .bullet, .bullet,
            .ordered(number: 1), .ordered(number: 12), .task(checked: false),
            .task(checked: true), .quote(depth: 1), .quote(depth: 2), .rule
        ])

        let fenced = NoteMarkdownParser.parse("```swift\n# not heading\n**x**\n````\nafter\n~~~\ncode")
        #expect(fenced.lines.map(\.kind) == [
            .fenceOpen(language: "swift"), .code, .code, .fenceClose, .paragraph,
            .fenceOpen(language: nil), .code
        ])
        #expect(fenced.fenceBlocks == [0...3, 5...6])
        #expect(fenced.inlines(of: fenced.lines[2]).isEmpty)

        let linkSource = "see [**a** b](https://x.com/(y)) now"
        let linkMD = NoteMarkdownParser.parse(linkSource)
        let inlines = linkMD.inlines(of: linkMD.lines[0])
        #expect(inlines.first?.kind == .link(destination: "https://x.com/(y)"))
        #expect(inlines.last?.kind == .strong)

        let emoji = "🧑🏽‍💻 **e\u{301}** 👍🏻"
        let emojiMD = NoteMarkdownParser.parse(emoji)
        let emojiSpan = emojiMD.inlines(of: emojiMD.lines[0])[0]
        #expect((emoji as NSString).substring(with: emojiSpan.range) == "**e\u{301}**")
        #expect((emoji as NSString).substring(with: emojiSpan.contentRange) == "e\u{301}")
    }

    @Test("Markdown editing plans lists, headings, inline toggles, tasks, and formatting state")
    func markdownEditingAndFormatting() {
        #expect(apply(.newline, "- item|") == "- item\n- |")
        #expect(apply(.newline, "1. a|\n2. b\n3. c") == "1. a\n2. |\n3. b\n4. c")
        #expect(apply(.deleteBackward, "> [!NOTE] |Title") == "|Title")
        #expect(apply(.indent, "- a\n- b|") == "- a\n    - b|")
        #expect(apply(.outdent, "- a\n    - b|") == "- a\n- b|")
        #expect(apply(.toggleInline(.bold), "a «bold» b") == "a **«bold»** b")
        #expect(apply(.toggleInline(.bold), "a **«bold»** b") == "a «bold» b")
        #expect(apply(.toggleInline(.highlight), "==|==") == "|")
        #expect(apply(.toggleLink, "see «docs»") == "see [docs](«url»)")
        #expect(apply(.setHeading(level: 2), "# Tit|le") == "## Tit|le")
        #expect(apply(.toggleTaskWithChildren(lineIndex: 0), "- [ ] p|\n    - [ ] c1\n- [ ] s")
            == "- [x] p|\n    - [x] c1\n- [ ] s")
        #expect(apply(.typedSpace, "  [ ]|") == "  - [ ] |")
        #expect(apply(.pasteURL(" https://a.com/x \n"), "see «docs» now") == "see [docs](https://a.com/x)| now")

        let (source, selection) = unmark("**bo|ld**")
        let fmt = NoteMarkdownEditing.formatting(
            source: source, selection: selection, markdown: NoteMarkdownParser.parse(source)
        )
        #expect(fmt.inlineStyles == [.bold])
        #expect(
            NoteMarkdownEditing.formatting(
                source: "", selection: NSRange(location: 0, length: 0), markdown: .empty
            ) == .plain
        )
    }

    @Test("Reveal policy, resting caret, Obsidian syntax, folding, auto-pair, and export")
    func revealObsidianAndExport() {
        let md = NoteMarkdownParser.parse("# a\nb **c**\n```\ncode\n```\nd\n")
        let revealed = Array(
            NoteRevealPolicy.revealedLines(
                selection: NSRange(location: 17, length: 0), markdown: md, isFocused: true
            )
        )
        #expect(revealed == [2, 3, 4])
        let resting = NoteRevealPolicy.restingCaret(
            7, from: 0, steppingByCharacter: false,
            markdown: NoteMarkdownParser.parse("a\nTry **bold** text\n"), revealed: []
        )
        #expect(resting == 8)
        let shifted = NoteRevealPolicy.shifted(
            IndexSet([1, 4]), editedOldLines: 0..<1, editedNewLines: 0..<2
        )
        #expect(shifted == IndexSet([0, 1, 2, 5]))

        let sample =
            "---\ntitle: MBA Plan\n---\n\n> [!WARNING] Deadline\n"
            + "> Submit ==Friday== and link [[Supply Chain|SC]].\n\n"
            + "$$\na^2 + b^2 = c^2\n$$\n\nPrice is $10 and $20 but formula is $x_1 + y_2$."
        let front = NoteMarkdownParser.parse(sample)
        if case .frontmatter = front.lines[0].kind, case .frontmatter = front.lines[2].kind {
            // ok
        } else {
            Issue.record("Expected frontmatter band")
        }
        let calloutIdx = front.lines.firstIndex {
            if case .callout(kind: .warning, edge: .top, isHeader: true, _) = $0.kind { return true }
            return false
        }
        #expect(calloutIdx != nil)
        if let bodyIdx = calloutIdx.map({ $0 + 1 }) {
            let inlines = front.inlines(of: front.lines[bodyIdx])
            #expect(inlines.contains { $0.kind == .highlight })
            #expect(inlines.contains {
                if case .wikilink(target: "Supply Chain", alias: "SC") = $0.kind { return true }
                return false
            })
        }

        let foldMD = NoteMarkdownParser.parse("# Top\nSub\n## Child\nDetail\n# Next")
        var foldState = NoteFoldState()
        let noteID = NoteID(rawValue: "Fold.md")
        #expect(foldState.foldableRange(startingAt: 0, in: foldMD) == 1...3)
        let toggled = foldState.toggle(lineIndex: 0, noteID: noteID, in: foldMD)
        #expect(toggled)
        #expect(foldState.hiddenLines(for: noteID, in: foldMD) == IndexSet(1...3))

        #expect(!NoteSlashCommand.matching("call").isEmpty)
        let wrapped = NoteAutoPair.planTyping(
            "*", selection: NSRange(location: 0, length: 5), in: Array("hello".utf16), markdown: .empty
        )
        #expect(wrapped?.replacement == "*hello*")
        let wikiSecond = NoteMarkdownParser.parse("- [")
        let wikiPlan = NoteAutoPair.planTyping(
            "[", selection: NSRange(location: 3, length: 0), in: wikiSecond.units, markdown: wikiSecond
        )
        #expect(wikiPlan?.replacement == "[]]")
        let bsPlan = NoteAutoPair.planBackspace(
            selection: NSRange(location: 4, length: 0), in: Array("a **** b".utf16)
        )
        #expect(bsPlan?.replacement == "")

        let html = NoteMarkdownExport.html(title: "Demo", from: "# Title\n\n==Hi== and [[Plan|P]]")
        #expect(
            html.contains("<title>Demo</title>")
                && html.contains("<mark>Hi</mark>")
                && html.contains("<h1>Title</h1>")
        )
        #expect(NoteMarkdownExport.plainText(from: "- [x] ==Done== with [[Note]]") == "[x] Done with Note")
    }

    private func unmark(_ marked: String) -> (String, NSRange) {
        var source = marked
        var selection = NSRange(location: 0, length: 0)
        if let caret = source.range(of: "|") {
            selection.location = source.utf16.distance(from: source.startIndex, to: caret.lowerBound)
            source.removeSubrange(caret)
        } else if let open = source.range(of: "«") {
            selection.location = source.utf16.distance(from: source.startIndex, to: open.lowerBound)
            source.removeSubrange(open)
            if let close = source.range(of: "»") {
                let endOffset = source.utf16.distance(from: source.startIndex, to: close.lowerBound)
                selection.length = endOffset - selection.location
                source.removeSubrange(close)
            }
        }
        return (source, selection)
    }

    private func apply(_ action: NoteEditAction, _ marked: String) -> String? {
        let (source, selection) = unmark(marked)
        let markdown = NoteMarkdownParser.parse(source)
        guard
            let plan = NoteMarkdownEditing.plan(
                action, source: source, selection: selection, markdown: markdown
            )
        else {
            return nil
        }
        let result = (source as NSString).replacingCharacters(in: plan.range, with: plan.replacement)
        let text = NSMutableString(string: result)
        if plan.selection.length == 0 {
            text.insert("|", at: plan.selection.location)
        } else {
            text.insert("»", at: NSMaxRange(plan.selection))
            text.insert("«", at: plan.selection.location)
        }
        return text as String
    }
}
