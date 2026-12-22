//
//  InlineTags.swift
//  LocalMind
//
//  Models put a little HTML in their Markdown: H<sub>2</sub>O, x<sup>2</sup>,
//  a <br> for a line break, <details> around something long. The chat only
//  draws Markdown, so the tags themselves were shown, and read out loud.
//

import Foundation

nonisolated enum InlineTags {
    /// Breaks a line without ending it, so the list item or heading it's in
    /// goes on.
    static let lineBreak = "\u{2028}"

    private static let known: Set<String> = [
        "br", "sub", "sup", "b", "strong", "i", "em", "u", "ins", "kbd", "mark", "small", "details", "summary"
    ]

    /// `markdown` with its few tags for formatting written as Markdown or as
    /// the characters they stand for. Text with any other tag in it is taken
    /// for HTML someone is asking about, and left alone; so is `code`.
    static func replacing(in markdown: String) -> String {
        guard markdown.contains("<"), markdown.contains(">") else { return markdown }
        let source = markdown as NSString
        let whole = NSRange(location: 0, length: source.length)
        var pieces: [(text: String, isCode: Bool)] = []
        var position = 0
        for match in codeSpan?.matches(in: markdown, range: whole) ?? [] {
            pieces.append((source.substring(with: NSRange(location: position, length: match.range.location - position)), false))
            pieces.append((source.substring(with: match.range), true))
            position = NSMaxRange(match.range)
        }
        pieces.append((source.substring(from: position), false))

        var found = false
        for piece in pieces where !piece.isCode {
            let text = piece.text as NSString
            for match in tag?.matches(in: piece.text, range: NSRange(location: 0, length: text.length)) ?? [] {
                guard known.contains(text.substring(with: match.range(at: 1)).lowercased()) else { return markdown }
                found = true
            }
        }
        guard found else { return markdown }
        return pieces.map { $0.isCode ? $0.text : written($0.text) }.joined()
    }

    private static let codeSpan = try? NSRegularExpression(pattern: "(`+)(?!`).+?(?<!`)\\1(?!`)")
    private static let tag = try? NSRegularExpression(pattern: #"</?([A-Za-z][A-Za-z0-9]*)(?:\s[^<>]*)?/?>"#)

    private static func written(_ text: String) -> String {
        var result = text
        // From the inside out: <b><i>x</i></b>.
        for _ in 0..<3 {
            let before = result
            result = replacingEach(#"<(sub|sup)>([^<>\n]{1,60})</\1>"#, in: result) { parts in
                script(parts[2], raised: parts[1].lowercased() == "sup")
            }
            result = replacingEach(#"<(b|strong|summary)>[ \t]*([^<>\n]*[^<>\s])[ \t]*</\1>"#, in: result) { "**\($0[2])**" }
            result = replacingEach(#"<(i|em)>[ \t]*([^<>\n]*[^<>\s])[ \t]*</\1>"#, in: result) { "*\($0[2])*" }
            result = replacingEach(#"<(u|ins|kbd|mark|small)>([^<>\n]*)</\1>"#, in: result) { $0[2] }
            if result == before { break }
        }
        result = replacingEach(#"</?(details)(?:\s[^<>]*)?>"#, in: result) { _ in "" }
        guard result.range(of: "<br", options: .caseInsensitive) != nil else { return result }
        return result.components(separatedBy: "\n").map { line in
            // A table's cells see to their own.
            guard !line.contains("|") else { return line }
            let ended = replacingEach(#"([ \t]*<br\s*/?>[ \t]*)+$"#, in: line) { _ in "" }
            return replacingEach(#"([ \t]*<br\s*/?>[ \t]*)"#, in: ended) { _ in lineBreak }
        }.joined(separator: "\n")
    }

    /// Raised or lowered characters where Unicode has them all. Otherwise a
    /// power keeps its "^", and anything else, such as a source's "[1]",
    /// stands as it is.
    private static func script(_ text: String, raised: Bool) -> String {
        if let characters = MathText.scripted(text, raised: raised) { return characters }
        let isPower = raised && text.allSatisfy { $0.isLetter || $0.isNumber || "+-/ ".contains($0) }
        guard isPower else { return text }
        return text.count == 1 ? "^\(text)" : "^(\(text))"
    }

    private static func replacingEach(_ pattern: String, in text: String, with written: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let source = text as NSString
        var result = ""
        var position = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: position, length: match.range.location - position))
            result += written((0..<match.numberOfRanges).map {
                match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0))
            })
            position = NSMaxRange(match.range)
        }
        return result + source.substring(from: position)
    }
}
