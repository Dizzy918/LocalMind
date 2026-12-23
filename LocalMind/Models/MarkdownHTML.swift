//
//  MarkdownHTML.swift
//  LocalMind
//
//  Messages as HTML for the HTML and PDF exports. Built on the chat view's
//  own block parser, so an export shows headings, lists, tables, quotes and
//  code the way the chat does; it used to print the raw markdown.
//

import Foundation

nonisolated enum MarkdownHTML {

    /// Set for a picture with more dots than points, such as a diagram.
    private static func width(of source: String) -> String {
        guard source.hasPrefix("data:image/png;base64,"),
              let start = Data(base64Encoded: String(source.dropFirst(22).prefix(4000))),
              let pixels = DiagramText.pixelsWide(png: start) else { return "" }
        let scale = DiagramText.dotsPerPoint(png: start)
        return scale == 1 ? "" : " width=\"\(Int((Double(pixels) / scale).rounded()))\""
    }

    static func html(from markdown: String) -> String {
        MessageMarkdownView.parse(markdown).map(html(for:)).joined(separator: "\n")
    }

    static func html(for block: MarkdownBlock) -> String {
        switch block {
        case .text(let text):
            return "<p>\(inline(text))</p>"
        case .code(let language, let code):
            let label = language.isEmpty ? "" : " data-language=\"\(escape(language))\""
            return "<pre\(label)><code>\(highlighted(code, language: language))</code></pre>"
        case .image(let source, let description):
            if source.lowercased().hasPrefix("data:image/") {
                return "<p><img src=\"\(escape(source))\" alt=\"\(escape(description))\"\(width(of: source))></p>"
            }
            // Linked rather than loaded: the PDF renderer would fetch it,
            // the same leak the chat view guards against.
            let name = escape(description.isEmpty ? source : description)
            guard let url = safeURL(source) else { return "<p>Image: \(name)</p>" }
            return "<p><a href=\"\(escape(url.absoluteString))\">Image: \(name)</a></p>"
        case .heading(let level, let text):
            // h1 is the export's title.
            let tag = "h\(min(level + 1, 6))"
            return "<\(tag)>\(inline(text))</\(tag)>"
        case .rule:
            return "<hr>"
        case .table(let table):
            return tableHTML(table)
        case .list(let items):
            let rows = items.map { item in
                let indent = item.level > 0 ? " style=\"margin-left: \(item.level * 24)px\"" : ""
                return "<div class=\"item\"\(indent)><span class=\"marker\">\(escape(item.marker))</span><span>\(inline(item.text))</span></div>"
            }
            return "<div class=\"list\">\(rows.joined())</div>"
        case .quote(let text):
            let content = MessageMarkdownView.quotedBlocks(text).map { $0.map(html(for:)).joined(separator: "\n") }
            return "<blockquote>\(content ?? inline(text))</blockquote>"
        case .attachment(let name, let text):
            // Folded, as in the chat: a printout or PDF shows the name, not
            // the whole file.
            return "<details class=\"attachment\"><summary>📄 \(escape(name))</summary><pre><code>\(escape(text))</code></pre></details>"
        }
    }

    /// Bold, italics, strikethrough, code spans and links, with everything
    /// else escaped. Only web and mail links stay links.
    static func inline(_ text: String) -> String {
        guard let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return lineBreaks(escape(text))
        }
        var html = ""
        for run in attributed.runs {
            var piece = lineBreaks(escape(String(attributed[run.range].characters)))
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) { piece = "<code>\(piece)</code>" }
            if intent.contains(.stronglyEmphasized) { piece = "<strong>\(piece)</strong>" }
            if intent.contains(.emphasized) { piece = "<em>\(piece)</em>" }
            if intent.contains(.strikethrough) { piece = "<del>\(piece)</del>" }
            if let link = run.link, let url = safeURL(link.absoluteString, allowingMail: true) {
                piece = "<a href=\"\(escape(url.absoluteString))\">\(piece)</a>"
            }
            html += piece
        }
        return html
    }

    /// `code` escaped, with keywords, strings, comments and numbers in
    /// `hl-` spans the export's stylesheet colours, as the chat does.
    static func highlighted(_ code: String, language: String) -> String {
        guard let grammar = SyntaxHighlighter.grammar(for: language) else { return escape(code) }
        let characters = Array(code)
        var html = ""
        var position = 0
        for token in SyntaxHighlighter.tokens(in: characters, grammar: grammar) {
            if token.range.lowerBound > position {
                html += escape(String(characters[position..<token.range.lowerBound]))
            }
            let kind: String
            switch token.kind {
            case .keyword: kind = "k"
            case .string: kind = "s"
            case .comment: kind = "c"
            case .number: kind = "n"
            case .added: kind = "a"
            case .removed: kind = "r"
            }
            html += "<span class=\"hl-\(kind)\">\(escape(String(characters[token.range])))</span>"
            position = token.range.upperBound
        }
        if position < characters.count {
            html += escape(String(characters[position...]))
        }
        return html
    }

    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func lineBreaks(_ html: String) -> String {
        html.replacingOccurrences(of: "\n", with: "<br>").replacingOccurrences(of: InlineTags.lineBreak, with: "<br>")
    }

    private static func safeURL(_ string: String, allowingMail: Bool = false) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased() else { return nil }
        let allowed = allowingMail ? ["http", "https", "mailto"] : ["http", "https"]
        return allowed.contains(scheme) ? url : nil
    }

    /// Whether a link in an answer may be opened: web and mail links only.
    static func isOpenableLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto"].contains(scheme)
    }

    private static func tableHTML(_ table: MarkdownTable) -> String {
        func align(_ column: Int) -> String {
            let alignment = column < table.alignments.count ? table.alignments[column] : .leading
            switch alignment {
            case .leading: return "left"
            case .center: return "center"
            case .trailing: return "right"
            }
        }
        let head = table.header.enumerated()
            .map { "<th style=\"text-align: \(align($0.offset))\">\(inline($0.element))</th>" }
            .joined()
        let body = table.rows.map { row in
            "<tr>" + row.enumerated()
                .map { "<td style=\"text-align: \(align($0.offset))\">\(inline($0.element))</td>" }
                .joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table>"
    }
}
