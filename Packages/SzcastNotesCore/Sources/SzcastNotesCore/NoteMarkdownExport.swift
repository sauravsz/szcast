import Foundation

/// Converts raw Markdown notes into plain text or standalone HTML without mutating source text.
public enum NoteMarkdownExport {
    public static func plainText(from source: String) -> String {
        let markdown = NoteMarkdownParser.parse(source)
        let ns = source as NSString
        var output: [String] = []
        output.reserveCapacity(markdown.lines.count)
        for (index, line) in markdown.lines.enumerated() {
            if case .frontmatter = line.kind { continue }
            if line.kind == .rule {
                output.append("---")
                continue
            }
            if case .fenceOpen = line.kind { continue }
            if line.kind == .fenceClose { continue }
            if let tableInfo = markdown.tableLines[index],
                tableInfo.isDelimiter
            {
                continue
            }
            let prefix: String
            switch line.kind {
            case .bullet: prefix = "• "
            case .ordered(let n): prefix = "\(n). "
            case .task(let checked): prefix = checked ? "[x] " : "[ ] "
            default: prefix = ""
            }
            let body = stripInlineSyntax(in: line, markdown: markdown, ns: ns)
            output.append(prefix + body)
        }
        if output.last?.isEmpty == true { output.removeLast() }
        return output.joined(separator: "\n")
    }

    public static func html(title: String, from source: String) -> String {
        let markdown = NoteMarkdownParser.parse(source)
        let ns = source as NSString
        var htmlLines: [String] = []
        var index = 0
        while index < markdown.lines.count {
            let line = markdown.lines[index]
            switch line.kind {
            case .frontmatter, .blank:
                index += 1
            case .heading(let level):
                let lvl = min(max(level, 1), 6)
                let content = inlineHTML(for: line, markdown: markdown, ns: ns)
                htmlLines.append("<h\(lvl)>\(content)</h\(lvl)>")
                index += 1
            case .rule:
                htmlLines.append("<hr>")
                index += 1
            case .bullet:
                var items: [String] = []
                while index < markdown.lines.count, case .bullet = markdown.lines[index].kind {
                    items.append("<li>\(inlineHTML(for: markdown.lines[index], markdown: markdown, ns: ns))</li>")
                    index += 1
                }
                htmlLines.append("<ul>\n" + items.joined(separator: "\n") + "\n</ul>")
            case .ordered:
                var items: [String] = []
                while index < markdown.lines.count, case .ordered = markdown.lines[index].kind {
                    items.append("<li>\(inlineHTML(for: markdown.lines[index], markdown: markdown, ns: ns))</li>")
                    index += 1
                }
                htmlLines.append("<ol>\n" + items.joined(separator: "\n") + "\n</ol>")
            case .task:
                var items: [String] = []
                while index < markdown.lines.count, case .task(let checked) = markdown.lines[index].kind {
                    let box = checked ? "<input type=\"checkbox\" checked disabled> " : "<input type=\"checkbox\" disabled> "
                    items.append("<li>\(box)\(inlineHTML(for: markdown.lines[index], markdown: markdown, ns: ns))</li>")
                    index += 1
                }
                htmlLines.append("<ul style=\"list-style:none;padding-left:0\">\n" + items.joined(separator: "\n") + "\n</ul>")
            case .quote:
                var quoteLines: [String] = []
                while index < markdown.lines.count, case .quote = markdown.lines[index].kind {
                    quoteLines.append(inlineHTML(for: markdown.lines[index], markdown: markdown, ns: ns))
                    index += 1
                }
                htmlLines.append("<blockquote>\(quoteLines.joined(separator: "<br>"))</blockquote>")
            case .callout(let kind, _, _, _):
                var heading = escapeHTML(kind.defaultTitle)
                var calloutBody: [String] = []
                var isFirst = true
                while index < markdown.lines.count, case .callout = markdown.lines[index].kind {
                    let lineHTML = inlineHTML(for: markdown.lines[index], markdown: markdown, ns: ns)
                    if isFirst {
                        isFirst = false
                        if !lineHTML.isEmpty { heading = lineHTML }
                    } else {
                        calloutBody.append(lineHTML)
                    }
                    index += 1
                }
                let bodySection = calloutBody.isEmpty ? "" : "<br>\(calloutBody.joined(separator: "<br>"))"
                htmlLines.append(
                    "<blockquote class=\"callout callout-\(kind.rawValue)\">"
                        + "<strong>\(heading)</strong>\(bodySection)</blockquote>")
            case .fenceOpen(let lang):
                var codeRows: [String] = []
                index += 1
                while index < markdown.lines.count {
                    if markdown.lines[index].kind == .fenceClose {
                        index += 1
                        break
                    }
                    codeRows.append(escapeHTML(ns.substring(with: markdown.lines[index].contentRange)))
                    index += 1
                }
                let cls = lang.map { " class=\"language-\(escapeHTML($0))\"" } ?? ""
                htmlLines.append("<pre><code\(cls)>\(codeRows.joined(separator: "\n"))</code></pre>")
            case .code, .fenceClose:
                htmlLines.append("<p>\(escapeHTML(ns.substring(with: line.contentRange)))</p>")
                index += 1
            case .mathBlock:
                var mathRows: [String] = []
                while index < markdown.lines.count, case .mathBlock = markdown.lines[index].kind {
                    let row = markdown.lines[index]
                    if row.markerRange == nil {
                        mathRows.append(escapeHTML(ns.substring(with: row.contentRange)))
                    }
                    index += 1
                }
                htmlLines.append("<pre class=\"math\">\(mathRows.joined(separator: "\n"))</pre>")
            case .table:
                var rowsHTML: [String] = []
                while index < markdown.lines.count, markdown.lines[index].kind == .table {
                    let info = markdown.tableLines[index]
                    if info?.isDelimiter != true {
                        let tag = info?.isHeader == true ? "th" : "td"
                        let cells = (info?.cellRanges ?? [markdown.lines[index].contentRange]).map {
                            let val = ns.substring(with: $0).trimmingCharacters(in: .whitespaces)
                            return "<\(tag)>\(escapeHTML(val))</\(tag)>"
                        }
                        rowsHTML.append("<tr>\(cells.joined())</tr>")
                    }
                    index += 1
                }
                htmlLines.append("<table>\n\(rowsHTML.joined(separator: "\n"))\n</table>")
            case .paragraph:
                htmlLines.append("<p>\(inlineHTML(for: line, markdown: markdown, ns: ns))</p>")
                index += 1
            }
        }
        let body = htmlLines.joined(separator: "\n")
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;line-height:1.6;
        max-width:720px;margin:2rem auto;padding:0 1rem;color:#1d1d1f;}
        pre,code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;background:#f4f4f6;border-radius:6px;}
        pre{padding:12px;overflow-x:auto;} code{padding:2px 5px;}
        blockquote{border-left:3px solid #ccc;margin:1rem 0;padding-left:1rem;color:#555;}
        table{border-collapse:collapse;width:100%;margin:1rem 0;} th,td{border:1px solid #ddd;padding:6px 10px;text-align:left;}
        mark{background:#ffe57f;padding:1px 3px;border-radius:3px;}
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private static func stripInlineSyntax(
        in line: NoteMarkdown.Line, markdown: NoteMarkdown, ns: NSString
    ) -> String {
        let contentStart: Int
        if case .callout(_, _, true, let titleOffset) = line.kind {
            contentStart = min(titleOffset, NSMaxRange(line.contentRange))
        } else {
            contentStart = line.contentRange.location
        }
        let contentLen = max(0, NSMaxRange(line.contentRange) - contentStart)
        let baseRange = NSRange(location: contentStart, length: contentLen)
        guard baseRange.length > 0 else { return "" }
        let hiddenRanges = markdown.inlines(of: line).flatMap(\.markerRanges)
            .filter { NSIntersectionRange($0, baseRange).length > 0 }
            .sorted { $0.location < $1.location }
        var result = ""
        var cursor = baseRange.location
        for marker in hiddenRanges {
            if marker.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: marker.location - cursor))
            }
            cursor = max(cursor, NSMaxRange(marker))
        }
        if NSMaxRange(baseRange) > cursor {
            result += ns.substring(with: NSRange(location: cursor, length: NSMaxRange(baseRange) - cursor))
        }
        return result
    }

    private static func inlineHTML(
        for line: NoteMarkdown.Line, markdown: NoteMarkdown, ns: NSString
    ) -> String {
        let contentStart: Int
        if case .callout(_, _, true, let titleOffset) = line.kind {
            contentStart = min(titleOffset, NSMaxRange(line.contentRange))
        } else {
            contentStart = line.contentRange.location
        }
        let contentLen = max(0, NSMaxRange(line.contentRange) - contentStart)
        let fullRange = NSRange(location: contentStart, length: contentLen)
        let spans = markdown.inlines(of: line)
            .filter { $0.range.location >= contentStart && NSMaxRange($0.range) <= NSMaxRange(fullRange) }
            .sorted { $0.range.location < $1.range.location }
        var topLevel: [NoteMarkdown.Inline] = []
        var occupiedEnd = contentStart
        for span in spans where span.range.location >= occupiedEnd {
            topLevel.append(span)
            occupiedEnd = NSMaxRange(span.range)
        }
        var output = ""
        var cursor = contentStart
        for span in topLevel {
            if span.range.location > cursor {
                output += escapeHTML(ns.substring(with: NSRange(location: cursor, length: span.range.location - cursor)))
            }
            let inner = escapeHTML(ns.substring(with: span.contentRange))
            switch span.kind {
            case .strong: output += "<strong>\(inner)</strong>"
            case .emphasis: output += "<em>\(inner)</em>"
            case .strongEmphasis: output += "<strong><em>\(inner)</em></strong>"
            case .strikethrough: output += "<del>\(inner)</del>"
            case .highlight: output += "<mark>\(inner)</mark>"
            case .code: output += "<code>\(inner)</code>"
            case .math: output += "<code class=\"math\">\(inner)</code>"
            case .link(let dest): output += "<a href=\"\(escapeHTML(dest))\">\(inner)</a>"
            case .wikilink(let target, _): output += "<a href=\"#\" data-note=\"\(escapeHTML(target))\">\(inner)</a>"
            case .autolink: output += "<a href=\"\(inner)\">\(inner)</a>"
            case .image(let dest, let alt): output += "<img src=\"\(escapeHTML(dest))\" alt=\"\(escapeHTML(alt))\">"
            }
            cursor = NSMaxRange(span.range)
        }
        if NSMaxRange(fullRange) > cursor {
            output += escapeHTML(ns.substring(with: NSRange(location: cursor, length: NSMaxRange(fullRange) - cursor)))
        }
        return output
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
