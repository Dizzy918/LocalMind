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
            case .prose(let lines):
                output += lines.compactMap(proseLine)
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

    /// One line of prose, or nil for a line that's only Markdown (a table's
    /// alignment row).
    private static func proseLine(_ line: String) -> String? {
        let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        var body = String(line.dropFirst(indent.count))

        // A rule ("---", "***", "___") stands alone; it reads as a blank line.
        let compact = body.replacingOccurrences(of: " ", with: "")
        if compact.count >= 3, let first = compact.first, "-*_".contains(first),
           compact.allSatisfy({ $0 == first }) {
            return ""
        }

        if isTableRow(body) {
            let cells = tableCells(body)
            if cells.allSatisfy(isAlignmentCell) { return nil }
            return indent + cells.map(inline).joined(separator: "\t")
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

    /// A row between pipes, as models write tables. Pipes at both ends, so
    /// "|x| = 3" stays maths.
    private static func isTableRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 2 && trimmed.hasPrefix("|") && trimmed.hasSuffix("|")
            && trimmed.dropFirst().dropLast().contains("|")
    }

    private static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        // "\|" is a pipe inside a cell.
        let placeholder = "\u{0}"
        return trimmed.replacingOccurrences(of: "\\|", with: placeholder)
            .components(separatedBy: "|")
            .map {
                $0.replacingOccurrences(of: placeholder, with: "|")
                    .trimmingCharacters(in: .whitespaces)
            }
    }

    private static func isAlignmentCell(_ cell: String) -> Bool {
        cell.range(of: #"^:?-{1,}:?$"#, options: .regularExpression) != nil
    }

    /// Inline Markdown: code spans first, so nothing inside them is touched.
    static func inline(_ text: String) -> String {
        var pieces: [String] = []
        var rest = Substring(text)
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
        var result = text
        for (pattern, template) in replacements {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result
    }
}
