//
//  MarkdownFence.swift
//  LocalMind
//
//  Fenced code blocks, found line by line as CommonMark does. The chat used
//  to split a message at every "```", so a block fenced with four backticks
//  (how a model shows a README that has code in it) or an attached file that
//  contained a fence came apart into stray text and code.
//

import Foundation

nonisolated struct MarkdownFence: Equatable, Sendable {
    /// "`" or "~".
    let marker: Character
    /// How many markers open the block; only as many or more close it.
    let length: Int
    /// How far in the opening fence is (a block inside a list item), a tab
    /// counting as four spaces.
    let indent: Int
    /// What follows the opening fence: the language, usually.
    let info: String

    /// The fence a line opens: three or more backticks or tildes after any
    /// indent, then an optional language. A backtick fence's language can't
    /// contain backticks, so "```a```" on one line is inline code.
    init?(openingLine line: String) {
        self.init(openingLine: line[...], indentedBy: 0)
    }

    private init?(openingLine line: Substring, indentedBy column: Int) {
        let space = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indent = space.reduce(column) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.dropFirst(space.count)
        guard let marker = rest.first, marker == "`" || marker == "~" else { return nil }
        let length = rest.prefix(while: { $0 == marker }).count
        guard length >= 3 else { return nil }
        let info = rest.dropFirst(length).trimmingCharacters(in: .whitespacesAndNewlines)
        if marker == "`" && info.contains("`") { return nil }
        self.marker = marker
        self.length = length
        self.indent = indent
        self.info = info
    }

    /// The language alone. Some models write more after it, such as
    /// "python title=\"app.py\"", "rust,ignore" or "swift:App.swift", or only
    /// the file's path; the code then had no colours and all of that for a
    /// label.
    var language: String {
        let named = info.drop(while: { "{. ".contains($0) }).prefix(while: { !" \t{},:".contains($0) })
        let isPlace = !named.isEmpty && named.allSatisfy(\.isNumber)
        let path = isPlace ? info.prefix(while: { $0 != " " }) : named
        guard let dot = path.lastIndex(of: ".") else { return isPlace ? "" : String(named) }
        let ending = String(path[path.index(after: dot)...])
        return isPlace || path.contains("/") || SyntaxHighlighter.grammar(for: ending) != nil ? ending : String(named)
    }

    /// `line` without the indent it shares with the opening fence.
    func unindented(_ line: String) -> String { Self.unindented(line, by: indent) }

    static func unindented(_ line: String, by indent: Int) -> String {
        var taken = 0
        let rest = line.drop { character in
            guard taken < indent, character == " " || character == "\t" else { return false }
            taken += character == "\t" ? 4 : 1
            return true
        }
        return String(rest)
    }

    /// Stands in for the words of a list item that starts with its code.
    static let codeItem = "\u{2060}"

    /// The fence opened right after a list marker ("1. ```bash"), and the
    /// item's own line without it. It was read as the item's words, so the
    /// closing fence opened a block instead, and the rest of the answer was
    /// shown as code.
    private static func openedByItem(_ line: String) -> (item: String, fence: MarkdownFence)? {
        guard line.contains("```") || line.contains("~~~"),
              let marker = line.range(of: #"^[ \t]*(?:[-*+]|[0-9]{1,9}[.)])[ \t]+(?=```|~~~)"#, options: .regularExpression)
        else { return nil }
        let column = line[marker].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        guard let fence = MarkdownFence(openingLine: line[marker.upperBound...], indentedBy: column),
              // "- ``` starts a block" is about fences, not one.
              !fence.info.contains(" ") || fence.info.contains("=") || fence.info.contains("{") else { return nil }
        return (line[marker] + codeItem, fence)
    }

    /// The fence `line` opens, on its own or as a list item's first thing.
    static func opened(by line: String) -> MarkdownFence? {
        openedByItem(line)?.fence ?? MarkdownFence(openingLine: line)
    }

    /// Whether `line` closes this block: nil if it doesn't; otherwise the
    /// code on the line before the fence ("" for a fence on its own line).
    /// Small models often end the last line of code with the fence
    /// ("print(x)```"), so a backtick fence also closes at the end of a line.
    func closingCode(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let run = trimmed.reversed().prefix(while: { $0 == marker }).count
        guard run >= length else { return nil }
        let before = trimmed.dropLast(run)
        if before.isEmpty { return "" }
        guard marker == "`" else { return nil }
        // Keep the line's indent: the caller strips the fence's share of it.
        let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
        return String(leading) + before.trimmingCharacters(in: .whitespaces)
    }

    /// A message split into its prose and its fenced code.
    enum Segment: Equatable, Sendable {
        case prose([String])
        /// An unclosed block runs to the end, as it does while streaming.
        case code(MarkdownFence, lines: [String])
    }

    /// The line that closes a block of Markdown with blocks of its own in it,
    /// which models fence no longer than the ones inside. Closed by the first
    /// of those, a README came out in pieces, and the rest of the answer as
    /// code. nil when it closes as any other block does.
    private static func endOfMarkdown(openedBy fence: MarkdownFence, in lines: [String], from start: Int) -> Int? {
        guard ["markdown", "md"].contains(fence.language.lowercased()) else { return nil }
        var inner: MarkdownFence?
        var hasInner = false
        for index in start..<lines.count {
            if let open = inner {
                if open.closingCode(in: lines[index]) != nil { inner = nil }
            } else if let opened = opened(by: lines[index]), opened.marker == fence.marker, !opened.info.isEmpty {
                inner = opened
                hasInner = true
            } else if fence.closingCode(in: lines[index]) != nil {
                // Unless the block was closed with the one in it, and this
                // opens the next.
                let isRight = hasInner && (endsClosed(lines[(index + 1)...]) || !endsClosed(lines[(start - 1)...]))
                return isRight ? index : nil
            }
        }
        return nil
    }

    /// Whether every block opened in `lines` is closed.
    private static func endsClosed(_ lines: ArraySlice<String>) -> Bool {
        var open: MarkdownFence?
        for line in lines {
            if let fence = open {
                if fence.closingCode(in: line) != nil { open = nil }
            } else {
                open = opened(by: line)
            }
        }
        return open == nil
    }

    static func segments(of text: String) -> [Segment] {
        var segments: [Segment] = []
        var prose: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let item = openedByItem(lines[index])
            guard let fence = item?.fence ?? MarkdownFence(openingLine: lines[index]) else {
                prose.append(lines[index])
                index += 1
                continue
            }
            if let item { prose.append(item.item) }
            if !prose.isEmpty {
                segments.append(.prose(prose))
                prose.removeAll()
            }
            var code: [String] = []
            index += 1
            let end = endOfMarkdown(openedBy: fence, in: lines, from: index)
            while index < lines.count {
                if end.map({ $0 == index }) ?? true, let last = fence.closingCode(in: lines[index]) {
                    if !last.isEmpty { code.append(last) }
                    break
                }
                code.append(lines[index])
                index += 1
            }
            index += 1
            segments.append(.code(fence, lines: code))
        }
        if !prose.isEmpty { segments.append(.prose(prose)) }
        return LinkReferences.resolved(segments)
    }

    /// `code` in a fence that nothing inside it can close: one backtick
    /// longer than the longest run in the code, and at least three.
    static func fenced(_ code: String, language: String = "") -> String {
        var longest = 0
        var current = 0
        for character in code {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\(language)\n\(code)\n\(fence)"
    }
}
