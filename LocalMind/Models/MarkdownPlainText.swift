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
                output += lines.map(fence.unindented)
            case .prose(let source):
                let lines = InlineTags.replacing(in: MathText.plain(in: source.joined(separator: "\n"))).components(separatedBy: "\n")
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
        return output.joined(separator: "\n").replacingOccurrences(of: InlineTags.lineBreak, with: "\n")
            .replacingOccurrences(of: MarkdownFence.codeItem, with: "")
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
        guard !line.isEmpty else { return "" }
        let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        var body = String(line.dropFirst(indent.count))

        // A rule ("---", "***", "___") stands alone; it reads as a blank line.
        // So does the "=====" under a title.
        let compact = body.replacingOccurrences(of: " ", with: "")
        if compact.count >= 3, let first = compact.first, "-*_=".contains(first),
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
        // An item written as a heading ("- ### Setup").
        body = body.replacingOccurrences(of: #"^(•|[0-9]{1,9}[.)])\s+#{1,6}\s+"#, with: "$1 ", options: .regularExpression)

        // A backslash at the end of a line only breaks it there.
        if body.hasSuffix("\\"), !body.hasSuffix("\\\\") { body.removeLast() }
        return indent + inline(body)
    }

    /// Inline Markdown. Code is set aside while the marks around it go:
    /// "**Run `make` first**" is bold from end to end, and with the text on
    /// each side of the code read by itself it kept its asterisks.
    static func inline(_ text: String) -> String {
        let source = MathText.plain(in: text)
        guard source.contains("`") else { return spans(source) }
        var code: [String] = []
        var prose = ""
        var rest = Substring(source)
        while let open = rest.firstIndex(of: "`") {
            let run = rest[open...].prefix(while: { $0 == "`" })
            prose += rest[..<open]
            rest = rest[run.endIndex...]
            // Closed by as many backticks as opened it, not by more or fewer:
            // "`` a`b ``" is a`b.
            guard let close = closing(run.count, in: rest) else {
                prose += run
                continue
            }
            // The spaces that let code begin or end with a backtick aren't
            // part of it. One on one side only is.
            let content = rest[..<close.lowerBound]
            let isPadded = content.hasPrefix(" ") && content.hasSuffix(" ") && content.contains { $0 != " " }
            code.append(String(isPadded ? content.dropFirst().dropLast() : content))
            prose.append(codePlace)
            rest = rest[close.upperBound...]
        }
        prose += rest
        let parts = spans(prose).components(separatedBy: String(codePlace))
        guard parts.count == code.count + 1 else { return text }
        return zip(parts, code + [""]).map { $0 + $1 }.joined()
    }

    /// Stands in for a code span; for private use, so no text has it.
    private static let codePlace: Character = "\u{F6FF}"

    /// The first run of exactly `length` backticks.
    private static func closing(_ length: Int, in text: Substring) -> Range<Substring.Index>? {
        var rest = text
        while let start = rest.firstIndex(of: "`") {
            let run = rest[start...].prefix(while: { $0 == "`" })
            if run.count == length { return run.startIndex..<run.endIndex }
            rest = rest[run.endIndex...]
        }
        return nil
    }

    private static let replacements: [(pattern: String, template: String)] = [
        // Images keep their description. Its length has a limit, here and
        // below, or a run of opening brackets, which a small model can get
        // stuck writing, was searched to its end from each of them.
        (#"!\[([^\]]{0,2000})\]\([^()]*(?:\([^()]*\)[^()]*)*\)"#, "$1"),
        // A link whose text is its address is just the address.
        (#"\[(https?://[^\]\s]+)\]\(\1\)"#, "$1"),
        (#"\[([^\]]{1,2000})\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#, "$1 ($2)"),
        (#"\[([^\]]{1,2000})\]\(<([^<>]+)>(?:\s+"[^"]*")?\)"#, "$1 ($2)"),
        (#"<(https?://[^>\s]+|[^<>@\s]+@[^<>@\s]+\.[^<>@\s]+)>"#, "$1"),
    ]

    /// Bold, italic and struck-through text.
    private static let emphasis: [(pattern: String, template: String)] = [
        // Asterisks alone are no emphasis: "Password: ********".
        (#"\*\*\*(?!\*)(.+?)\*\*\*"#, "$1"),
        (#"\*\*(?!\*)(.+?)\*\*"#, "$1"),
        // Nor are underscores, which are the blanks of an exercise:
        // "I _____ a student" lost them when it was copied.
        (#"(?<!\w)___(?![_\s])(.+?)(?<!\s)___(?!\w)"#, "$1"),
        (#"(?<!\w)__(?![_\s])(.+?)(?<!\s)__(?!\w)"#, "$1"),
        (#"(?<!~)~~(?![~\s])(.+?)(?<![~\s])~~(?!~)"#, "$1"),
        // Single asterisks only around words, so "2 * 3 * 4" stays. Chinese
        // and Japanese have no spaces around the ones they stress.
        (#"(?<![A-Za-z0-9_*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![A-Za-z0-9_*])"#, "$1"),
        // Single underscores only at word edges, so snake_case stays.
        (#"(?<![\w_])_(?!\s)([^_\n]+?)(?<!\s)_(?![\w_])"#, "$1"),
    ]

    private static func spans(_ text: String) -> String {
        // No rule for links has anything to find without "](" or "<".
        replacing(text.contains("](") || text.contains("<") ? replacements + emphasis : emphasis, in: text)
    }

    /// `text` with only its emphasis markers taken out.
    static func withoutEmphasis(_ text: String) -> String {
        replacing(emphasis, in: text)
    }

    private static func replacing(_ rules: [(pattern: String, template: String)], in text: String) -> String {
        // Most lines have no marks in them, and going over each with every
        // rule made copying a long answer slow.
        guard text.contains(where: { "*_~[<&\\".contains($0) }) else { return text }
        var result = hidingEscapes(in: text)
        for (pattern, template) in rules {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        if result.contains("&") {
            result = SpreadsheetText.decodeEntities(DocumentImporter.decodingNamedEntities(result))
        }
        return showingEscaped(in: result)
    }

    // A backslash makes the mark after it an ordinary character: "snake\_case"
    // is snake_case, and "5 \* 3" has no emphasis in it. The backslashes used
    // to be copied, and read out, with the text.

    /// Where an escaped mark waits, among the characters set aside for
    /// private use, while the marks that mean something are taken out.
    private static let hidden: UInt32 = 0xF700

    private static func hidingEscapes(in text: String) -> String {
        guard text.contains("\\") else { return text }
        var result = String.UnicodeScalarView()
        var isEscaped = false
        for scalar in text.unicodeScalars {
            if isEscaped {
                isEscaped = false
                let isMark = scalar.isASCII && (33...126).contains(scalar.value) && !scalar.properties.isAlphabetic
                    && !(48...57).contains(scalar.value)
                if isMark, let stand = Unicode.Scalar(hidden + scalar.value) {
                    result.append(stand)
                } else {
                    result.append("\\")
                    result.append(scalar)
                }
            } else if scalar == "\\" {
                isEscaped = true
            } else {
                result.append(scalar)
            }
        }
        if isEscaped { result.append("\\") }
        return String(result)
    }

    private static func showingEscaped(in text: String) -> String {
        guard text.unicodeScalars.contains(where: { (hidden + 33...hidden + 126).contains($0.value) }) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (hidden + 33...hidden + 126).contains(scalar.value), let mark = Unicode.Scalar(scalar.value - hidden) {
                result.append(mark)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}
