//
//  TableExport.swift
//  LocalMind
//
//  A table in an answer, for a spreadsheet, a document or a file. Each cell
//  is a text of its own on screen, so a table couldn't be selected and copied.
//

import Foundation

nonisolated enum TableExport {
    /// The header and the rows, as they read: without asterisks or backticks.
    static func rows(of table: MarkdownTable) -> [[String]] {
        ([table.header] + table.rows).map { $0.map(plain) }
    }

    /// For pasting: Numbers and Excel put each cell where it belongs.
    static func tabSeparated(_ table: MarkdownTable) -> String {
        rows(of: table).map { row in
            row.map { $0.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ") }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func commaSeparated(_ table: MarkdownTable) -> String {
        rows(of: table).map { row in
            row.map { cell in
                cell.contains { ",;\"".contains($0) || $0.isNewline }
                    ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\r\n") + "\r\n"
    }

    /// For Mail, Pages and Notes, where it's pasted as a table.
    static func html(_ table: MarkdownTable) -> String {
        let lines = rows(of: table).enumerated().map { index, row in
            let tag = index == 0 ? "th" : "td"
            let cells = row.enumerated().map { column, cell in
                let alignment = column < table.alignments.count ? table.alignments[column] : .leading
                let side = alignment == .leading ? "left" : alignment == .center ? "center" : "right"
                let text = cell.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                    .split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "<br>")
                return "<\(tag) style=\"text-align: \(side)\">\(text)</\(tag)>"
            }
            return "<tr>\(cells.joined())</tr>"
        }
        return "<meta charset=\"utf-8\"><table border=\"1\" cellspacing=\"0\" cellpadding=\"4\">\(lines.joined())</table>"
    }

    private static func plain(_ cell: String) -> String {
        let text = MessageMarkdownView.breakingLines(cell)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let read = try? AttributedString(markdown: text, options: options) else { return text }
        return String(read.characters).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
