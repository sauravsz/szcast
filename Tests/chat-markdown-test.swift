import AppKit
import SwiftUI

@main
@MainActor
struct ChatMarkdownTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static let reply = """
        # Apple notes

        An apple a day, says [the guide](https://example.com/guide). Another apple follows.

        - First apple
          - Nested apple
        - Second item

        3. Numbered apple

        > Quoted apple

        ```swift
        let apple = 1
        ```

        | Fruit | Apple? |
        | - | - |
        | One | apple |
        | Two | apple |

        ## Second section

        A final paragraph.
        """

    static func main() {
        failedRepliesColourOnlyTheirNote()
        textReadsAsTheReplyDoes()
        onlyWebAndMailLinksOpen()
        formulasAreOneCharacterEach()
        formulasTypesetByTheirStructure()
        wideFormulasShrinkToTheLine()
        equationsStillArrivingHoldTheirPlace()
        collapsibleDirectivesAndArtifactSnippets()
        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func render(
        _ message: ChatMessage, citations: [String: Int] = [:]
    ) -> ChatRenderedText {
        guard case .text(let text)? = message.segments.first else { fatalError("a text segment") }
        return ChatMarkdownRenderer(
            ChatMarkdownSource(
                blocks: MarkdownBlock.parse(text, midStream: message.isArriving(segmentAt: 0, of: 1)),
                citations: citations, prefix: [0], failedFrom: nil, metrics: .standard)
        ).render()
    }

    static func failedRepliesColourOnlyTheirNote() {
        let blocks = MarkdownBlock.parse("The partial answer.\n\nCancelled", midStream: false)
        func rendered(failedFrom: Int?) -> NSAttributedString {
            ChatMarkdownRenderer(
                ChatMarkdownSource(
                    blocks: blocks, citations: [:], prefix: [0],
                    failedFrom: failedFrom, metrics: .standard)
            ).render().string
        }
        let error = NSColor(Theme.Colors.destructive)
        func colour(_ text: NSAttributedString, at index: Int) -> NSColor? {
            text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        }
        let note = rendered(failedFrom: 1)
        expect(colour(note, at: 0) == NSColor.labelColor, "what the model wrote keeps its colour")
        expect(colour(note, at: note.length - 1) == error, "the note saying why is the error")
        let plain = rendered(failedFrom: nil)
        expect(
            colour(plain, at: plain.length - 1) == NSColor.labelColor, "a reply that did not fail is plain")
        expect(plain.string == note.string, "the colouring never changes the text")
    }

    static func textReadsAsTheReplyDoes() {
        let rendered = render(
            ChatMessage(role: .assistant, text: reply),
            citations: ["https://example.com/guide": 1])
        let text = rendered.string.string
        expect(text.hasPrefix("Apple notes\n"), "a heading is its own line")
        expect(text.contains("Second section\nA final paragraph"), "both sections share one rendered string")
        expect(
            text.contains("says the guide. [1]Another") || text.contains("says the guide.[1] Another"),
            "the citation closes the sentence that cited it: \(text.debugDescription)")
        expect(
            text.contains("•\tFirst apple\n•\tNested apple"), "bullets read as bullets, nested ones too")
        expect(text.contains("3.\tNumbered apple"), "a numbered list keeps its own start")
        expect(text.contains("let apple = 1"), "code is part of the selectable text")
        expect(!text.hasSuffix("\n"), "no empty line is left under the reply")
        expect(
            rendered.codeBlocks.map(\.code) == ["let apple = 1"]
                && rendered.codeBlocks.first?.language == "swift",
            "each code block is known, for its Copy button")
    }

    static func attachments(in string: NSAttributedString) -> [(range: NSRange, cell: NSTextAttachmentCell?)]
    {
        var found: [(NSRange, NSTextAttachmentCell?)] = []
        let whole = NSRange(location: 0, length: string.length)
        string.enumerateAttribute(.attachment, in: whole) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            found.append((range, attachment.attachmentCell as? NSTextAttachmentCell))
        }
        return found
    }

    static func formulasAreOneCharacterEach() {
        let text = "Roots \\(x^2\\) and $y$.\n\n$$\\frac{a}{b}$$\n\nAt $5 or $10, $\\foo$."
        let rendered = render(ChatMessage(role: .assistant, text: text)).string
        let found = attachments(in: rendered)
        expect(found.count == 3, "two inline formulas and one display formula, got \(found.count)")
        expect(
            found.allSatisfy { $0.range.length == 1 && $0.cell is MathAttachmentCell }, "each draws one cell")
        expect(
            found.map { $0.cell?.accessibilityRole() } == Array(repeating: .image, count: found.count)
                && found.first?.cell?.accessibilityLabel() == "\\(x^2\\)",
            "VoiceOver meets each formula as an image named by its source")
        let sources = found.map {
            rendered.attribute(ChatMarkdownRenderer.mathSource, at: $0.range.location, effectiveRange: nil)
                as? String
        }
        expect(
            sources == ["\\(x^2\\)", "$y$", "$$\\frac{a}{b}$$"],
            "each formula carries its source as written, got \(sources)")
        let plain = rendered.string
        expect(
            plain.contains("At $5 or $10, $\\foo$."),
            "prices and a formula outside the subset read as the reply wrote them")
        let display = found[2].range.location
        let style = rendered.attribute(.paragraphStyle, at: display, effectiveRange: nil) as? NSParagraphStyle
        expect(style?.alignment == .center, "a display formula is centred on its own line")
    }

    static func formulasTypesetByTheirStructure() {
        guard let engine = MathLayoutEngine(size: 20),
            let fraction = MathFormula(tex: #"\frac{a}{b}"#, source: "", display: true),
            let letter = MathFormula(tex: "a", source: "", display: true),
            let squared = MathFormula(tex: "a^2", source: "", display: false),
            let fenced = MathFormula(
                tex: #"\left( \frac{\frac{a}{b}}{c} \right)"#, source: "", display: true),
            let spaced = MathFormula(tex: "a+b", source: "", display: false),
            let unary = MathFormula(tex: "-b", source: "", display: false)
        else {
            expect(false, "STIX Two Math and the formulas load")
            return
        }
        let a = engine.layout(letter)
        let over = engine.layout(fraction)
        expect(
            over.ascent > a.ascent && over.descent > a.descent, "a fraction stands above and below the line")
        let power = engine.layout(squared)
        expect(power.ascent > a.ascent && power.width > a.width, "a superscript rides up and to the right")
        let parens = engine.layout(fenced)
        expect(parens.height > engine.layout(fraction).height, "\\left( grows to hold what it fences")
        expect(
            engine.layout(spaced).width > engine.layout(unary).width,
            "a binary plus takes medium spaces, a leading minus none")
        expect(
            MathFormula(tex: #"\left( a \\ b \right)"#, source: "", display: true) == nil,
            "a row break inside \\left is refused rather than half-drawn")
    }

    /// Quick AI's narrow column shrinks a long equation rather than letting it run off the edge.
    static func wideFormulasShrinkToTheLine() {
        guard let engine = MathLayoutEngine(size: 20),
            let formula = MathFormula(
                tex: String(repeating: "a + ", count: 40) + "a", source: "", display: true)
        else {
            expect(false, "a long formula typesets")
            return
        }
        let box = engine.layout(formula)
        let cell = MathAttachmentCell(box: box, color: .labelColor, label: "")
        let container = NSTextContainer(size: CGSize(width: 200, height: 1000))
        container.lineFragmentPadding = 0
        let frame = cell.cellFrame(
            for: container, proposedLineFragment: CGRect(x: 0, y: 0, width: 200, height: 20),
            glyphPosition: .zero, characterIndex: 0)
        expect(
            box.width > 200 && abs(frame.width - 200) < 0.5, "the formula fits the line, got \(frame.width)")
        expect(
            abs(frame.height / frame.width - box.height / box.width) < 0.001, "it shrinks without distorting")
    }

    /// Mid-stream, an open display equation is a centred placeholder and an inline one is withheld.
    static func equationsStillArrivingHoldTheirPlace() {
        let text = "An apple \\(y\\) then apple.\n\n$$\n\\frac{apple}{b"
        let streaming = ChatMessage(role: .assistant, text: text, state: .streaming)
        let rendered = render(streaming).string
        expect(
            rendered.string.hasSuffix("then apple.\n…") && !rendered.string.contains("frac"),
            "the unfinished equation draws as a placeholder, got \(rendered.string.debugDescription)")
        let dots = (rendered.string as NSString).range(of: "…")
        let style =
            rendered.attribute(.paragraphStyle, at: dots.location, effectiveRange: nil) as? NSParagraphStyle
        expect(style?.alignment == .center, "the placeholder sits where the equation will, centred")
        let inline = render(
            ChatMessage(role: .assistant, text: "Roots are \\(x = \\frac{1}{", state: .streaming))
        expect(inline.string.string == "Roots are ", "an inline equation still arriving is withheld")
    }

    /// A reply is untrusted: one click on a `file:` or app-scheme link must launch nothing.
    static func onlyWebAndMailLinksOpen() {
        let text = """
            [web](https://example.com) [mail](mailto:a@example.com) \
            [file](file:///Applications/Calculator.app) [app](x-apple.systempreferences:security)
            """
        let rendered = render(ChatMessage(role: .assistant, text: text)).string
        var links: [String] = []
        rendered.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
        }
        expect(
            links == ["https://example.com", "mailto:a@example.com"],
            "only web and mail links stay clickable, got \(links)")
    }

    static func collapsibleDirectivesAndArtifactSnippets() {
        let md = """
            Intro line.

            :::collapsible{title="Quiz Answer"}
            Hidden details with **apple** inside.

            ```mermaid
            graph TD;
              A-->B;
            ```
            :::

            Outro paragraph with apple.
            """
        let blocks = MarkdownBlock.parse(md, midStream: false)
        expect(blocks.count == 3, "parses intro, collapsible directive, and outro cleanly")
        guard case .collapsible(let title, let inner) = blocks[1] else {
            expect(false, "middle block must be collapsible")
            return
        }
        expect(title == "Quiz Answer", "directive title parses cleanly")
        expect(inner.count == 2, "collapsible holds inner paragraph and fenced mermaid block")
        let snippets = MarkdownBlock.codeSnippets(in: blocks)
        expect(
            snippets.count == 1 && snippets[0].language == "mermaid",
            "extracts nested mermaid snippet for preview switcher")
    }
}
