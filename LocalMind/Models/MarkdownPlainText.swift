//
//  MarkdownPlainText.swift
//  LocalMind
//
//  An answer without its Markdown, for pasting where Markdown shows as
//  asterisks and pound signs: Mail, Pages, a form on a web page.
//

import Foundation

nonisolated enum MarkdownPlainText {
    /// `markdown` as plain text: code keeps its text without the fences,
    /// headings and quotes lose their markers, bullets become "•", table
    /// rows become tab-separated cells (so they paste into a spreadsheet as
    /// columns), and emphasis, inline code and links keep only their words —
    /// a link's address follows in brackets when it isn't the text itself.
    static func convert(_ markdown: String) -> String {
        var output: [String] = []
        for segment in MarkdownFence.segments(of: markdown) {
            switch segment {
            case .code(let fence, let lines):
                output += lines.map { line in
                    let indent = line.prefix(while: { $0 == " " }).count
                    return String(line.dropFirst(min(indent, fence.indent)))
                }
            case .prose(let source):
                let lines = MathText.plain(in: source.joined(separator: "\n")).components(separatedBy: "\n")
                var index = 0
                while index < lines.count {
                    // A table as the chat shows one: a header, an alignment
                    // row, then rows until a blank line.
                    if let found = MessageMarkdownView.table(in: lines, at: index) {
                        let indent = String(lines[index].prefix(while: { $0 == " " || $0 == "\t" }))
                        output += ([found.0.header] + found.0.rows).map { cells in
                            // A cell's own line break would end the row.
                            indent + cells.map { inline($0.replacingOccurrences(of: "\n", with: " ")) }.joined(separator: "\t")
                        }
                        index = found.1
                    } else {
                        output.append(proseLine(lines[index]))
                        index += 1
                    }
                }
            }
        }
        return output.joined(separator: "\n")
    }

    /// The start of `markdown` as plain text on one line, cut at `limit`
    /// characters with "…" — for a notification or a row in a list.
    static func oneLine(_ markdown: String, limit: Int) -> String {
        let flattened = convert(markdown)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > limit else { return flattened }
        return String(flattened.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// One line of prose.
    private static func proseLine(_ line: String) -> String {
        let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        var body = String(line.dropFirst(indent.count))

        // A rule ("---", "***", "___") stands alone; it reads as a blank line.
        let compact = body.replacingOccurrences(of: " ", with: "")
        if compact.count >= 3, let first = compact.first, "-*_".contains(first),
           compact.allSatisfy({ $0 == first }) {
            return ""
        }

        // Quote markers, as many as are nested.
        while body.hasPrefix(">") {
            body = String(body.dropFirst())
            if body.hasPrefix(" ") { body = String(body.dropFirst()) }
        }

        if let heading = body.range(of: #"^#{1,6}(\s+|$)"#, options: .regularExpression) {
            body = String(body[heading.upperBound...])
            body = body.replacingOccurrences(of: #"\s+#+\s*$"#, with: "", options: .regularExpression)
        } else if let task = body.range(of: #"^[-*+]\s+\[( |x|X)\]\s+"#, options: .regularExpression) {
            let done = body[task].contains("x") || body[task].contains("X")
            body = (done ? "☑ " : "☐ ") + body[task.upperBound...]
        } else if let bullet = body.range(of: #"^[-*+]\s+"#, options: .regularExpression) {
            body = "• " + body[bullet.upperBound...]
        }

        return indent + inline(body)
    }

    /// Inline Markdown: code spans first, so nothing inside them is touched.
    static func inline(_ text: String) -> String {
        var pieces: [String] = []
        var rest = Substring(MathText.plain(in: text))
        while let open = rest.firstIndex(of: "`") {
            let run = rest[open...].prefix(while: { $0 == "`" })
            let afterRun = rest[run.endIndex...]
            guard let close = afterRun.range(of: String(run)) else { break }
            pieces.append(spans(String(rest[..<open])))
            pieces.append(String(afterRun[..<close.lowerBound]).trimmingCharacters(in: .whitespaces))
            rest = afterRun[close.upperBound...]
        }
        pieces.append(spans(String(rest)))
        return pieces.joined()
    }

    private static let replacements: [(pattern: String, template: String)] = [
        // Images keep their description.
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
        // A link whose text is its address is just the address.
        (#"\[(https?://[^\]\s]+)\]\(\1\)"#, "$1"),
        (#"\[([^\]]+)\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#, "$1 ($2)"),
        (#"<(https?://[^>\s]+)>"#, "$1"),
    ] + emphasis

    /// Bold, italic and struck-through text.
    private static let emphasis: [(pattern: String, template: String)] = [
        (#"\*\*\*(.+?)\*\*\*"#, "$1"),
        (#"\*\*(.+?)\*\*"#, "$1"),
        (#"(?<![\w])__(.+?)__(?![\w])"#, "$1"),
        (#"~~(.+?)~~"#, "$1"),
        // Single asterisks only around words, so "2 * 3 * 4" stays.
        (#"(?<![\w*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![\w*])"#, "$1"),
        // Single underscores only at word edges, so snake_case stays.
        (#"(?<![\w_])_(?!\s)([^_\n]+?)(?<!\s)_(?![\w_])"#, "$1"),
    ]

    private static func spans(_ text: String) -> String {
        replacing(replacements, in: text)
    }

    /// `text` with only its emphasis markers taken out.
    static func withoutEmphasis(_ text: String) -> String {
        replacing(emphasis, in: text)
    }

    private static func replacing(_ rules: [(pattern: String, template: String)], in text: String) -> String {
        var result = text
        for (pattern, template) in rules {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result
    }
}
