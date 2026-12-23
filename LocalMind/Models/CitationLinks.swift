//
//  CitationLinks.swift
//  LocalMind
//
//  "[2]" in an answer stands for the second passage the model was given.
//  It was plain text, and nothing said which of the sources it meant.
//

import Foundation

nonisolated enum CitationLinks {
    /// Opens nothing by itself: only a message with sources listens for it.
    /// Pointing at the number shows it, so it's a word that says something.
    static let scheme = "passage"

    /// "[2]", "[1, 3]" and "【2】" or "【2†source】", as some models put it.
    /// Code and links come first, so that nothing in them is taken for one;
    /// "[2](…)" and "[2]: …" are links of the answer's own.
    private static let pattern = try! NSRegularExpression(
        pattern: #"`+[^`]*`+|!?\[[^\[\]]*\]\([^)]*\)|\$[^$\n]+\$|(?<!\\)\[(\^?\d{1,2}(?:\s*,\s*\^?\d{1,2})*)\](?![(:])|【(\d{1,2})(?:†[^】\n]*)?】"#
    )

    /// `markdown` with each number of a passage as a link to it. `count` is
    /// how many passages there are; other numbers stay as they are.
    static func linking(_ markdown: String, count: Int) -> String {
        rewriting(markdown, count: count) { numbers in
            numbers.map { "[[\($0)]](\(scheme):\($0))" }.joined()
        }
    }

    /// The passages `markdown` names.
    static func numbers(in markdown: String, count: Int) -> Set<Int> {
        var found: Set<Int> = []
        _ = rewriting(markdown, count: count) { numbers in
            found.formUnion(numbers)
            return ""
        }
        return found
    }

    /// The passage a link made here is for.
    static func number(of url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }

    private static func rewriting(_ markdown: String, count: Int, with link: ([Int]) -> String) -> String {
        guard count > 0, markdown.contains("[") || markdown.contains("【") else { return markdown }
        let lines = markdown.components(separatedBy: "\n")
        // It has a list of addresses for its numbers itself.
        guard !lines.contains(where: { LinkReferences.definition(in: $0).map { Int($0.label) != nil } ?? false }) else {
            return markdown
        }
        var fence: MarkdownFence?
        return lines.map { line -> String in
            if let open = fence {
                if open.closingCode(in: line) != nil { fence = nil }
                return line
            }
            if let opened = MarkdownFence.opened(by: line) {
                fence = opened
                return line
            }
            return rewriting(line: line, count: count, with: link)
        }.joined(separator: "\n")
    }

    private static func rewriting(line: String, count: Int, with link: ([Int]) -> String) -> String {
        let text = line as NSString
        var result = ""
        var cursor = 0
        for match in pattern.matches(in: line, range: NSRange(location: 0, length: text.length)) {
            let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard range.location != NSNotFound else { continue }
            let numbers = text.substring(with: range).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard !numbers.isEmpty, numbers.allSatisfy({ (1...count).contains($0) }) else { continue }
            result += text.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + link(numbers)
            cursor = NSMaxRange(match.range)
        }
        return cursor == 0 ? line : result + text.substring(from: cursor)
    }
}
