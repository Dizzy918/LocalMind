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
    /// Spaces before the opening fence (a block inside a list item).
    let indent: Int
    /// What follows the opening fence: the language, usually.
    let info: String

    /// The fence a line opens: three or more backticks or tildes after any
    /// indent, then an optional language. A backtick fence's language can't
    /// contain backticks, so "```a```" on one line is inline code.
    init?(openingLine line: String) {
        let indent = line.prefix(while: { $0 == " " }).count
        let rest = line.dropFirst(indent)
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

    static func segments(of text: String) -> [Segment] {
        var segments: [Segment] = []
        var prose: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            guard let fence = MarkdownFence(openingLine: lines[index]) else {
                prose.append(lines[index])
                index += 1
                continue
            }
            if !prose.isEmpty {
                segments.append(.prose(prose))
                prose.removeAll()
            }
            var code: [String] = []
            index += 1
            while index < lines.count {
                if let last = fence.closingCode(in: lines[index]) {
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
        return segments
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
