//
//  MessageMarkdownView.swift
//  LocalMind
//

import SwiftUI
import AppKit

nonisolated enum MarkdownBlock: Hashable, Sendable {
    case text(String)
    case code(language: String, code: String)
    case image(source: String, description: String = "")
    case heading(level: Int, text: String)
    case rule
    case table(MarkdownTable)
    case list([MarkdownListItem])
    case quote(String)
    /// A file attached to a message ("📄 name:" over its text in a fence),
    /// shown folded: its text is often thousands of lines.
    case attachment(name: String, text: String)
}

/// One item of a bulleted, numbered or task list.
nonisolated struct MarkdownListItem: Hashable, Sendable {
    /// Nesting depth, 0 for the outermost list.
    var level: Int
    /// What's shown before the text: a bullet, "3." or a checkbox.
    var marker: String
    var text: String
}

/// A GitHub-style pipe table.
nonisolated struct MarkdownTable: Hashable, Sendable {
    enum Alignment: Hashable, Sendable { case leading, center, trailing }

    var header: [String]
    var alignments: [Alignment]
    /// Each row has exactly as many cells as the header.
    var rows: [[String]]
}

struct MessageMarkdownView: View {
    let text: String
    /// The words Find in Conversation is on, marked where they appear.
    @Environment(\.revealedText) private var revealedText
    @Environment(\.revealedPlace) private var revealedPlace
    @Environment(\.citedSources) private var citedSources
    @Environment(\.messageTextSize) private var textSize

    @Environment(\.isTextArriving) private var isTextArriving

    private var blocks: [MarkdownBlock] { Self.cachedParse(text, isArriving: isTextArriving) }

    /// Rows are rebuilt as a long chat scrolls, and each rebuild parsed its
    /// message again; finished messages don't change, so their blocks are
    /// kept.
    /// NSCache is safe to use from any thread.
    private nonisolated(unsafe) static let parseCache: NSCache<NSString, ParsedBlocks> = {
        let cache = NSCache<NSString, ParsedBlocks>()
        cache.countLimit = 400
        return cache
    }()

    /// For text still coming in, each word of which is a new text: one long
    /// answer used to push every finished message out of the cache above,
    /// and leave hundreds of copies of itself there instead.
    private nonisolated(unsafe) static let arrivingCache: NSCache<NSString, ParsedBlocks> = {
        let cache = NSCache<NSString, ParsedBlocks>()
        cache.countLimit = 8
        return cache
    }()

    private nonisolated final class ParsedBlocks {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    nonisolated static func cachedParse(_ text: String, isArriving: Bool = false) -> [MarkdownBlock] {
        let key = text as NSString
        let cache = isArriving ? arrivingCache : parseCache
        if let cached = cache.object(forKey: key) { return cached.blocks }
        let blocks = parse(text)
        cache.setObject(ParsedBlocks(blocks), forKey: key)
        return blocks
    }

    /// Splits a message into renderable blocks. `Text` only understands
    /// inline markdown, so headings, rules, tables, fenced code and images are
    /// lifted out here; they used to show as raw "##", "---" and pipes.
    nonisolated static func parse(_ text: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        let segments = MarkdownFence.segments(of: text)
        var openList: [Int] = []
        var index = 0
        while index < segments.count {
            switch segments[index] {
            case .prose(var lines):
                // "📄 name:" right above an unlabelled block is a file the
                // user attached; its text becomes the attachment.
                var attachment: MarkdownBlock?
                if index + 1 < segments.count,
                   case .code(let fence, let codeLines) = segments[index + 1], fence.info.isEmpty,
                   let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                   let name = attachmentName(in: lines[last]) {
                    lines.removeSubrange(last...)
                    attachment = .attachment(name: name, text: codeBody(codeLines, fenceIndent: fence.indent))
                }
                appendProse(lines, to: &result, openList: &openList)
                if let attachment {
                    result.append(attachment)
                    index += 1
                }
            case .code(let fence, let lines):
                result.append(.code(language: fence.language, code: codeBody(lines, fenceIndent: fence.indent)))
            }
            index += 1
        }
        return result
    }

    private nonisolated static func appendProse(_ lines: [String], to result: inout [MarkdownBlock], openList: inout [Int]) {
        // Formulas first: a line of one can start with a "-" or hold a "|",
        // which would be taken for a list or a table.
        // The first line keeps its indent, which tells an item after a block
        // of code which list it's in. Without it, the item came out a level
        // above the ones after it.
        let text = InlineTags.replacing(in: MathText.replacing(in: lines.joined(separator: "\n")))
        guard let start = text.firstIndex(where: { !$0.isWhitespace }) else { return }
        let lineStart = text[..<start].lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let indent = String(text[lineStart..<start])
        let trimmed = indent + text[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        for block in splitTextAndImages(trimmed) {
            if case .text(let run) = block {
                result.append(contentsOf: splitHeadingsAndRules(run, openList: &openList))
            } else {
                result.append(block)
            }
        }
    }

    /// The file name in an attachment's "📄 name:" line.
    nonisolated static func attachmentName(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("📄 "), trimmed.hasSuffix(":") else { return nil }
        let name = trimmed.dropFirst(2).dropLast().trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// A fence's lines as code. Indentation is kept: trimming all whitespace
    /// stripped the first line's, so an indented snippet came out skewed.
    /// As in CommonMark, a fence indented N spaces takes up to N off each line.
    nonisolated static func codeBody(_ lines: [String], fenceIndent: Int) -> String {
        var lines = lines.map { MarkdownFence.unindented($0, by: fenceIndent) }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Lifts ATX headings ("## Title"), thematic breaks ("---"), pipe tables,
    /// lists and block quotes out of a text run; everything else stays
    /// together as inline-markdown text.
    ///
    /// `openList` holds the indents of the list before `text`, and is left
    /// with those of the last one in it: code or an indented paragraph under
    /// an item doesn't end its list, and items after it go on where it was.
    private nonisolated static func splitHeadingsAndRules(_ text: String, openList: inout [Int]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var buffer: [String] = []
        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.text(joined)) }
            buffer.removeAll()
        }
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Text at the margin ends a list, unless it's right under an item:
            // "4. Plan your day" with a sentence about it on the next line.
            if let first = line.first, first != " ", first != "\t", listMarker(in: line) == nil,
               index == 0 || lines[index - 1].allSatisfy(\.isWhitespace) { openList = [] }
            if let found = table(in: lines, at: index) {
                flush()
                blocks.append(.table(found.0))
                index = found.1
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while index < lines.count {
                    let quoteLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard quoteLine.hasPrefix(">") else { break }
                    var content = quoteLine.dropFirst()
                    if content.first == " " { content = content.dropFirst() }
                    quoted.append(String(content))
                    index += 1
                }
                let text = quoted.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { blocks.append(.quote(text)) }
                continue
            }
            if listMarker(in: line) != nil, !isRule(trimmed) {
                flush()
                let (items, next) = list(in: lines, at: index, indents: &openList)
                blocks.append(.list(items))
                index = next
                continue
            }
            index += 1
            if let level = headingLevel(of: trimmed) {
                flush()
                blocks.append(.heading(level: level, text: headingText(of: trimmed, level: level)))
            } else if isRule(trimmed) {
                if trimmed.allSatisfy({ $0 == "-" }), let title = buffer.last, isUnderlined(title, by: trimmed.count) {
                    buffer.removeLast()
                    flush()
                    blocks.append(.heading(level: 2, text: title.trimmingCharacters(in: .whitespaces)))
                } else {
                    flush()
                    blocks.append(.rule)
                }
            } else if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "=" }), let title = buffer.last,
                      !title.trimmingCharacters(in: .whitespaces).isEmpty {
                // A title underlined with "=====", as in a README.
                buffer.removeLast()
                flush()
                blocks.append(.heading(level: 1, text: title.trimmingCharacters(in: .whitespaces)))
            } else {
                buffer.append(line)
            }
        }
        flush()
        return blocks
    }

    /// Whether dashes under `title` make it a heading, rather than mark off
    /// what follows: when it's bold, or they're about as long as it is.
    /// Markdown has them always do so, but models often mean a line.
    private nonisolated static func isUnderlined(_ title: String, by dashes: Int) -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, title.count <= 80 else { return false }
        if title.count > 4, title.hasPrefix("**"), title.hasSuffix("**"), !title.dropFirst(2).dropLast(2).contains("**") { return true }
        return dashes > 3 && abs(title.count - dashes) <= 3
    }

    /// The words of a heading line. A closing run of #s is decoration
    /// ("## Title ##"), but only after a space: "## Learning C#" used to
    /// be shown as "Learning C".
    nonisolated static func headingText(of line: String, level: Int) -> String {
        let title = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
        let closing = title.reversed().prefix(while: { $0 == "#" }).count
        let body = title.dropLast(closing)
        guard closing > 0, let last = body.last, last.isWhitespace else { return title }
        return body.trimmingCharacters(in: .whitespaces)
    }

    /// 1–6 for "# " … "###### "; nil otherwise ("#hashtag" isn't a heading).
    nonisolated static func headingLevel(of line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard let first = rest.first, first == " " || first == "\t" else { return nil }
        guard !rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return hashes
    }

    /// A table whose header row is `lines[index]`, and the index of the
    /// first line after it. As on GitHub, the header must be followed by a
    /// delimiter row ("|---|:-:|") with the same number of cells; the body
    /// runs until a blank line or a line without a pipe.
    nonisolated static func table(in lines: [String], at index: Int) -> (MarkdownTable, Int)? {
        guard index + 1 < lines.count, lines[index].contains("|"),
              let alignments = delimiterAlignments(lines[index + 1]) else { return nil }
        let header = tableCells(lines[index], columns: alignments.count).map(breakingLines)
        guard header.count == alignments.count else { return nil }
        var rows: [[String]] = []
        var next = index + 2
        while next < lines.count {
            let line = lines[next]
            guard line.contains("|"), !line.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            let cells = tableCells(line, columns: header.count).map(breakingLines)
            rows.append((0..<header.count).map { $0 < cells.count ? cells[$0] : "" })
            next += 1
        }
        return (MarkdownTable(header: header, alignments: alignments, rows: rows), next)
    }

    /// A table cell with each `<br>` as a line break: a row is one line of
    /// Markdown, so that's how a model puts two lines in a cell, and the
    /// tag itself used to be shown. One inside `code` stays as written.
    nonisolated static func breakingLines(_ cell: String) -> String {
        guard cell.contains("<"),
              let regex = try? NSRegularExpression(pattern: #"`[^`]+`|[ \t]*(<br[ \t]*/?>)[ \t]*"#, options: .caseInsensitive) else { return cell }
        let ns = cell as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: cell, range: NSRange(location: 0, length: ns.length))
        where match.range(at: 1).location != NSNotFound {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + "\n"
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The blocks of a quote that holds more than a run of text, such as a
    /// list or code; nil for a plain one. Quotes nested absurdly deep are
    /// left as text rather than drawn one inside another.
    nonisolated static func quotedBlocks(_ quoted: String) -> [MarkdownBlock]? {
        let depth = quoted.components(separatedBy: "\n")
            .map { $0.prefix(while: { $0 == ">" || $0 == " " }).filter { $0 == ">" }.count }
            .max() ?? 0
        guard depth <= 6 else { return nil }
        let blocks = cachedParse(quoted)
        if blocks.allSatisfy({ if case .text = $0 { return true } else { return false } }) { return nil }
        return blocks
    }

    /// The column alignments a delimiter row sets, or nil if it isn't one.
    private nonisolated static func delimiterAlignments(_ line: String) -> [MarkdownTable.Alignment]? {
        guard line.contains("|") else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in tableCells(line) {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        return alignments
    }

    /// A row's cells, split on pipes; the outer pipes are optional and `\|`
    /// is a pipe inside a cell. So is one in code when the row would have more
    /// than `columns` cells: models write "`a || b`" without the escapes, and
    /// what came after it was pushed out of the table.
    nonisolated static func tableCells(_ line: String, columns: Int? = nil) -> [String] {
        let cells = splitCells(line, keepingCode: false)
        guard let columns, cells.count > columns, line.contains("`") else { return cells }
        return splitCells(line, keepingCode: true)
    }

    private nonisolated static func splitCells(_ line: String, keepingCode: Bool) -> [String] {
        var row = Substring(line.trimmingCharacters(in: .whitespaces))
        if row.hasPrefix("|") { row = row.dropFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row = row.dropLast() }
        let characters = Array(row)
        var cells: [String] = []
        var current = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if keepingCode, character == "`" {
                let end = endOfCode(in: characters, from: index)
                current += String(characters[index..<end]).replacingOccurrences(of: "\\|", with: "|")
                index = end
                continue
            }
            index += 1
            if character == "\\" {
                guard index < characters.count else { current.append(character); break }
                if characters[index] != "|" { current.append(character) }
                current.append(characters[index])
                index += 1
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// Where the code opening at `start` ends, or just its backticks when
    /// it's never closed.
    private nonisolated static func endOfCode(in characters: [Character], from start: Int) -> Int {
        func endOfRun(at position: Int) -> Int {
            characters[position...].firstIndex { $0 != "`" } ?? characters.count
        }
        let opened = endOfRun(at: start)
        var index = opened
        while let next = characters[index...].firstIndex(of: "`") {
            let end = endOfRun(at: next)
            if end - next == opened - start { return end }
            index = end
        }
        return opened
    }

    /// A list item's indent, marker and text, or nil if the line isn't one.
    /// "- ", "* ", "+ " start a bullet, "1. " or "1) " a numbered item.
    nonisolated static func listMarker(in line: String) -> (indent: Int, marker: String, text: String)? {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
            .reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        let marker: Substring
        if let first = rest.first, "-*+".contains(first) {
            marker = rest.prefix(1)
        } else {
            let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
            guard (1...9).contains(digits.count),
                  let delimiter = rest.dropFirst(digits.count).first, delimiter == "." || delimiter == ")" else { return nil }
            marker = rest.prefix(digits.count + 1)
        }
        let afterMarker = rest.dropFirst(marker.count)
        guard let space = afterMarker.first, space == " " || space == "\t" else { return nil }
        let text = afterMarker.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (indent, String(marker), text)
    }

    /// The list starting at `lines[index]`, and the index of the first line
    /// after it. Deeper-indented items nest; an indented line that isn't an
    /// item continues the one before it; a blank line between items is
    /// allowed, and anything else ends the list. `indents` are those of the
    /// items around the first one, if it goes on with a list.
    private nonisolated static func list(in lines: [String], at index: Int, indents: inout [Int]) -> ([MarkdownListItem], Int) {
        var items: [MarkdownListItem] = []
        var next = index
        while next < lines.count {
            let line = lines[next]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let parsed = listMarker(in: line), !isRule(trimmed) {
                while indents.count > 1, let last = indents.last, parsed.indent < last { indents.removeLast() }
                if items.isEmpty, let first = indents.first, parsed.indent < first { indents = [] }
                if indents.isEmpty || parsed.indent > indents[indents.count - 1] { indents.append(parsed.indent) }
                let level = indents.count - 1
                var text = parsed.text == MarkdownFence.codeItem ? "" : parsed.text
                // "- ### Setup" is a title for the item; its #s were shown.
                if let heading = headingLevel(of: text) {
                    let title = headingText(of: text, level: heading)
                    text = title.contains("**") ? title : "**\(title)**"
                }
                let shown = displayMarker(parsed.marker, level: level, text: text)
                items.append(MarkdownListItem(level: level, marker: shown.marker, text: shown.text))
            } else if trimmed.isEmpty {
                // Keep going only if another item follows the blank line(s).
                var lookahead = next + 1
                while lookahead < lines.count, lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                guard lookahead < lines.count, listMarker(in: lines[lookahead]) != nil else { break }
                next = lookahead
                continue
            } else if !items.isEmpty, let empty = listMarker(in: line + " " + MarkdownFence.codeItem), empty.text == MarkdownFence.codeItem {
                // Nothing after the marker, or nothing yet while an answer
                // comes in: a stray "-" under the list until its first word.
                let level = min(indents.lastIndex { $0 <= empty.indent } ?? 0, items[items.count - 1].level + 1)
                items.append(MarkdownListItem(level: level, marker: displayMarker(empty.marker, level: level, text: "").marker, text: ""))
            } else if let first = line.first, first == " " || first == "\t", !items.isEmpty,
                      headingLevel(of: trimmed) == nil, !isRule(trimmed), !trimmed.hasPrefix(">"), table(in: lines, at: next) == nil {
                // Two spaces or a backslash at the end of a line break it
                // there: "**Title**  " over its description.
                var before = items[items.count - 1].text
                let isBroken = lines[next - 1].hasSuffix("  ") || before.hasSuffix("\\")
                if before.hasSuffix("\\") { before.removeLast() }
                items[items.count - 1].text = before.isEmpty ? trimmed : before + (isBroken ? "\n" : " ") + trimmed
            } else {
                break
            }
            next += 1
        }
        return (items, next)
    }

    /// Bullets become •, ◦ and ▪ by depth; numbers stay; "[ ]" and "[x]"
    /// after a bullet become checkboxes.
    private nonisolated static func displayMarker(_ marker: String, level: Int, text: String) -> (marker: String, text: String) {
        guard "-*+".contains(marker) else { return (marker, text) }
        let lowered = text.lowercased()
        if lowered.hasPrefix("[ ] ") { return ("☐", String(text.dropFirst(4))) }
        if lowered.hasPrefix("[x] ") { return ("☑", String(text.dropFirst(4))) }
        let bullets = ["•", "◦", "▪"]
        return (bullets[min(level, bullets.count - 1)], text)
    }

    private nonisolated static func isRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    /// Splits a text run on `![alt](src)` image markers and returns alternating
    /// text and image blocks. The src can be an http(s) URL or a `data:` URI.
    /// One inside `code` is an example of how to write it, and stays text.
    private nonisolated static func splitTextAndImages(_ text: String) -> [MarkdownBlock] {
        guard text.contains("!["), text.contains("](") else { return [.text(text)] }
        // The address may hold a pair of brackets of its own ("Mars_(planet).png"),
        // and the picture may be a link, as badges are: "[![alt](src)](page)".
        // Written so that a picture of several megabytes, all in the address,
        // doesn't exhaust the matcher.
        let balanced = #"[^()]*(?:\([^()]*\)[^()]*)*"#
        let picture = #"!\[([^\]]{0,2000})\]\(((?=[^)])"# + balanced + #")\)"#
        let address = #"\("# + balanced + #"\)"#
        let pattern = #"`[^`\n]+`|\["# + picture + #"\]"# + address + "|" + picture
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [.text(text)]
        }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { $0.range(at: 2).location != NSNotFound || $0.range(at: 4).location != NSNotFound }
        guard !matches.isEmpty else { return [.text(text)] }

        var blocks: [MarkdownBlock] = []
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let textRange = NSRange(location: cursor, length: match.range.location - cursor)
                let chunk = ns.substring(with: textRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !chunk.isEmpty { blocks.append(.text(chunk)) }
            }
            // ![alt](src "title"): the title isn't part of the address, and
            // left on it the picture couldn't be found.
            let first = match.range(at: 2).location != NSNotFound ? 1 : 3
            let src = ns.substring(with: match.range(at: first + 1))
                .replacingOccurrences(of: #"\s+("[^"]*"|'[^']*')\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let description = MarkdownPlainText.inline(ns.substring(with: match.range(at: first)))
            blocks.append(.image(source: src, description: description))
            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let chunk = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { blocks.append(.text(chunk)) }
        }

        return blocks
    }

    var body: some View {
        let blocks = self.blocks
        let places = revealedPlace == nil ? [] : Self.places(in: blocks, holding: revealedText)
        let match = places.isEmpty ? nil : places[min(revealedPlace ?? 0, places.count - 1)]
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                blockView(block, isLast: offset == blocks.count - 1)
                    .background(alignment: .top) {
                        if offset == match { Color.clear.frame(height: 1).id(Self.matchID) }
                    }
                    .background {
                        // Which of them it's on, when there are more.
                        if offset == match, places.count > 1 {
                            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                                .fill(AppTheme.Colors.accentPrimary.opacity(0.12))
                                .padding(-4)
                        }
                    }
            }
        }
        // Answers can be steered by a document or web page the model read,
        // so only web and mail links open. A localmind:// link would start a
        // new request with its prompt, and file or app links run things.
        .environment(\.openURL, OpenURLAction { url in
            if let number = CitationLinks.number(of: url) {
                PassagePopover.show(number, of: citedSources)
                return .handled
            }
            return MarkdownHTML.isOpenableLink(url) ? .systemAction : .discarded
        })
    }

    /// Where Find scrolls to in the message it's on. It centred the message,
    /// so in an answer longer than the window the words were out of sight.
    nonisolated static let matchID = "find-match"

    /// The blocks with the words Find is on: the places it stops at. It went
    /// from message to message, past everything but the first in a long
    /// answer.
    nonisolated static func places(in blocks: [MarkdownBlock], holding term: String?) -> [Int] {
        guard let term = term?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty else { return [] }
        return blocks.indices.filter { index in
            let block = blocks[index]
            let texts: [String]
            switch block {
            case .text(let text), .quote(let text), .heading(_, let text), .code(_, let text), .attachment(_, let text):
                texts = [text]
            case .image(_, let description): texts = [description]
            case .list(let items): texts = items.map(\.text)
            case .table(let table): texts = table.header + table.rows.flatMap { $0 }
            case .rule: texts = []
            }
            return texts.contains { $0.localizedStandardContains(term) }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, isLast: Bool) -> some View {
        switch block {
        case .text(let t):
            Self.inline(t, marking: revealedText)
                .font(Self.bodyFont(textSize))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let code):
            CodeBlockView(language: lang, code: code, isWhole: !isTextArriving || !isLast, pageFiles: { PageText.files(for: code, in: blocks) })
        case .attachment(let name, let attached):
            AttachmentBlockView(name: name, text: attached)
        case .image(let source, let description):
            InlineImageView(source: source, description: description)
        case .heading(let level, let title):
            Self.inline(title, marking: revealedText)
                .font(Self.headingFont(level, textSize: textSize))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? AppTheme.Spacing.xs : 0)
        case .rule:
            Divider()
        case .table(let table):
            ChartableTable(table: table)
        case .list(let items):
            MarkdownListView(items: items)
        case .quote(let quoted):
            HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(AppTheme.Colors.textTertiary)
                    .frame(width: 3)
                // A list or code in a quote used to show as raw
                // dashes and backticks.
                if Self.quotedBlocks(quoted) != nil {
                    MessageMarkdownView(text: quoted)
                        .environment(\.revealedPlace, nil)
                } else {
                    Self.inline(quoted, marking: revealedText)
                        .font(Self.bodyFont(textSize))
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension MessageMarkdownView {
    /// Inline markdown as text, with `term` marked wherever it appears.
    static func inline(_ markdown: String, marking term: String?) -> Text {
        guard let marked = marked(markdown, term: term) else { return Text(LocalizedStringKey(markdown)) }
        return Text(marked)
    }

    /// The inline markdown with every occurrence of `term` marked, ignoring
    /// case and accents as Find does. nil when there's nothing to mark.
    nonisolated static func marked(_ markdown: String, term: String?) -> AttributedString? {
        guard let term = term?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty,
              markdown.localizedStandardContains(term),
              var attributed = try? AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
              ) else { return nil }
        return mark(&attributed, term: term) ? attributed : nil
    }

    /// Marks `term` wherever it appears; false when it doesn't.
    @discardableResult
    nonisolated static func mark(_ attributed: inout AttributedString, term: String) -> Bool {
        var found = false
        var start = attributed.startIndex
        while start < attributed.endIndex,
              let range = attributed[start...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].backgroundColor = Color.yellow.opacity(0.45)
            found = true
            start = range.upperBound
        }
        return found
    }

    static func bodyFont(_ textSize: Double) -> Font {
        .system(size: MessageTextSize.scaled(14, to: textSize))
    }

    static func headingFont(_ level: Int, textSize: Double = MessageTextSize.standard) -> Font {
        switch level {
        case 1: return .system(size: MessageTextSize.scaled(20, to: textSize), weight: .bold)
        case 2: return .system(size: MessageTextSize.scaled(17, to: textSize), weight: .bold)
        case 3: return .system(size: MessageTextSize.scaled(15, to: textSize), weight: .semibold)
        default: return .system(size: MessageTextSize.scaled(14, to: textSize), weight: .semibold)
        }
    }
}

extension EnvironmentValues {
    /// Ticks the task that says this, or unticks it, in a text that's one's
    /// own. Without it a checkbox is only shown.
    @Entry var tickTask: ((String) -> Void)?
}

struct MarkdownListView: View {
    let items: [MarkdownListItem]
    @Environment(\.revealedText) private var revealedText
    @Environment(\.messageTextSize) private var textSize
    @Environment(\.tickTask) private var tickTask

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                // The marker sits in its own column, so a wrapped line lines
                // up with the text rather than running under the bullet.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let tickTask, item.marker == "☐" || item.marker == "☑" {
                        Button { tickTask(item.text) } label: {
                            Image(systemName: item.marker == "☑" ? "checkmark.square.fill" : "square")
                                .foregroundStyle(item.marker == "☑" ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary)
                        }
                        .buttonStyle(.roomy)
                        .accessibilityLabel((item.marker == "☑" ? "Done: " : "To do: ") + item.text)
                    } else {
                        Text(item.marker)
                            .font(MessageMarkdownView.bodyFont(textSize).monospacedDigit())
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                    MessageMarkdownView.inline(item.text, marking: revealedText)
                        .font(MessageMarkdownView.bodyFont(textSize))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(item.level) * 18)
            }
        }
    }
}

struct MarkdownTableView: View {
    let table: MarkdownTable
    @Environment(\.revealedText) private var revealedText
    @Environment(\.messageTextSize) private var textSize

    @Environment(\.isTextArriving) private var isTextArriving
    @State private var isHovering = false
    @State private var didCopy = false

    /// Narrower than this and a column breaks its words apart.
    private static let narrowestColumn: CGFloat = 64

    /// Every column in the width there is, or, when that leaves them too
    /// narrow to read, a wider table to scroll sideways: ten columns in a
    /// small window showed a letter or two on each line.
    var body: some View {
        let columns = CGFloat(max(table.header.count, 1))
        ViewThatFits(in: .horizontal) {
            grid
                .frame(minWidth: 0, idealWidth: columns * Self.narrowestColumn, maxWidth: .infinity)
            ScrollView(.horizontal) {
                grid.frame(width: columns * 110)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isHovering || didCopy, !isTextArriving { buttons }
        }
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
        .accessibilityAction(named: "Copy Table", copy)
        .accessibilityAction(named: "Save Table as CSV", save)
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            button("square.and.arrow.down", help: "Save as a spreadsheet file (CSV)…", action: save)
            button(didCopy ? "checkmark" : "doc.on.doc", help: didCopy ? "Copied" : "Copy table", action: copy)
        }
        .background(AppTheme.Colors.codeHeader, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(AppTheme.Colors.border, lineWidth: 1))
        .padding(4)
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(didCopy && symbol == "checkmark" ? .green : .secondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// As a table for a document and as cells for a spreadsheet; each takes
    /// the one it knows.
    private func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(TableExport.html(table), forType: .html)
        board.setString(TableExport.tabSeparated(table), forType: .tabularText)
        board.setString(TableExport.tabSeparated(table), forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "table.csv"
        panel.canCreateDirectories = true
        // With its mark, or Excel takes the text for Windows' own and garbles
        // the accents.
        let text = "\u{FEFF}" + TableExport.commaSeparated(table)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private var grid: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
                    self.cell(cell, column: column, isHeader: true)
                }
            }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Divider()
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        self.cell(cell, column: column, isHeader: false)
                    }
                }
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                .stroke(AppTheme.Colors.border, lineWidth: 1)
        )
    }

    /// Only a header cell fills its row's height, for its background. With
    /// every cell doing so the rows shared the table's height equally: a long
    /// cell was cut to "The usual choice,…" and the short rows stood too tall.
    private func cell(_ text: String, column: Int, isHeader: Bool) -> some View {
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        return MessageMarkdownView.inline(text, marking: revealedText)
            .font(.system(size: MessageTextSize.scaled(13, to: textSize), weight: isHeader ? .semibold : .regular))
            .foregroundStyle(AppTheme.Colors.textPrimary)
            .multilineTextAlignment(Self.textAlignment(alignment))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: isHeader ? .infinity : nil, alignment: Self.frameAlignment(alignment))
            .background(isHeader ? AppTheme.Colors.codeHeader : Color.clear)
    }

    private static func textAlignment(_ alignment: MarkdownTable.Alignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private static func frameAlignment(_ alignment: MarkdownTable.Alignment) -> Alignment {
        switch alignment {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }
}

struct InlineImageView: View {
    let source: String
    /// The picture's alt text: read by VoiceOver, and shown wherever the
    /// picture itself isn't. It used to be dropped.
    var description = ""
    /// Remote images wait for a click. Fetching them as soon as an answer
    /// rendered let a model — or a web page a tool read into the chat —
    /// smuggle conversation text out in the image's URL.
    @State private var allowRemote = false

    var body: some View {
        if source.hasPrefix("data:") {
            if let image = decodeDataURI(source) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480)
                    .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
                    .accessibilityLabel(spokenDescription)
            } else {
                Text("⚠️ Could not decode image" + suffix)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
        } else if let url = URL(string: source),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            if allowRemote {
                remoteImage(url)
            } else {
                Button {
                    allowRemote = true
                } label: {
                    Label("Load image from \(url.host ?? "the web")" + suffix, systemImage: "photo")
                        .font(AppTheme.Typography.captionSecondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(source)
            }
        } else {
            Text("⚠️ Image not shown: \(description.isEmpty ? String(source.prefix(80)) : description)")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(.secondary)
        }
    }

    private var suffix: String { description.isEmpty ? "" : ": \(description)" }
    private var spokenDescription: String { description.isEmpty ? "Picture" : description }

    private func remoteImage(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                ProgressView().frame(maxWidth: 480, minHeight: 100)
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480)
                    .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
                    .accessibilityLabel(spokenDescription)
            case .failure:
                Text("⚠️ Failed to load image" + suffix)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            @unknown default:
                EmptyView()
            }
        }
    }

    /// Decoded once, not on every redraw of the message.
    private func decodeDataURI(_ uri: String) -> NSImage? {
        DecodedImageCache.shared.image(forKey: "data-uri-\(uri.count)-\(uri.hashValue)") {
            guard let commaIdx = uri.firstIndex(of: ",") else { return nil }
            let base64Part = String(uri[uri.index(after: commaIdx)...])
            guard let data = Data(base64Encoded: base64Part) else { return nil }
            return NSImage(data: data)
        }
    }
}

/// An attached file's text, folded to a row that names it; expanding shows
/// the text as it was sent.
/// Find in Conversation's text, set on the message holding the current
/// match, so a folded attachment that contains it opens to show it.
private nonisolated struct RevealedTextKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    nonisolated var revealedText: String? {
        get { self[RevealedTextKey.self] }
        set { self[RevealedTextKey.self] = newValue }
    }
}

private nonisolated struct RevealedPlaceKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// Which of the message's places with that text Find is on.
    nonisolated var revealedPlace: Int? {
        get { self[RevealedPlaceKey.self] }
        set { self[RevealedPlaceKey.self] = newValue }
    }
}

private nonisolated struct CitedSourcesKey: EnvironmentKey {
    static let defaultValue: [MessageSource] = []
}

extension EnvironmentValues {
    /// The passages the numbers in an answer stand for.
    nonisolated var citedSources: [MessageSource] {
        get { self[CitedSourcesKey.self] }
        set { self[CitedSourcesKey.self] = newValue }
    }
}

private nonisolated struct TextArrivingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the text shown is an answer still coming in.
    nonisolated var isTextArriving: Bool {
        get { self[TextArrivingKey.self] }
        set { self[TextArrivingKey.self] = newValue }
    }
}

struct AttachmentBlockView: View {
    let name: String
    let text: String

    @State private var isExpanded = false
    @Environment(\.revealedText) private var revealedText

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Button {
                withAnimation(AppTheme.Animations.quick) { isExpanded.toggle() }
            } label: {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    Text(name)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(Self.size(of: text))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide the attached text" : "Show the attached text")
            .accessibilityLabel("\(name), attached")
            .accessibilityHint(isExpanded ? "Hides its text" : "Shows its text")

            if isExpanded {
                CodeBlockView(language: "", code: text)
            }
        }
        .padding(AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.6))
        )
        .onAppear(perform: revealIfFound)
        .onChange(of: revealedText) { _, _ in revealIfFound() }
    }

    /// Opens when the search's current match is in this file's text: the
    /// chat scrolled to the message, but the word was folded out of sight.
    private func revealIfFound() {
        guard !isExpanded, Self.contains(text, revealedText) else { return }
        isExpanded = true
    }

    nonisolated static func contains(_ text: String, _ query: String?) -> Bool {
        guard let query, !query.isEmpty else { return false }
        return text.localizedStandardContains(query)
    }

    /// "12 lines", or the characters of a one-line text.
    nonisolated static func size(of text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines == 1 ? "\(text.count.formatted()) characters" : "\(lines.formatted()) lines"
    }
}

/// A diagram in an answer, no larger than it was drawn.
private struct DiagramPicture: View {
    let diagram: Diagram

    var body: some View {
        Image(nsImage: diagram.image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: diagram.image.size.width, maxHeight: min(diagram.image.size.height, 640))
            .accessibilityLabel("Diagram")
            .accessibilityHint("Show Code has its text")
            .contextMenu { PictureActions(data: diagram.png, image: diagram.image, name: "Diagram") }
            .onTapGesture(count: 2) { PictureActions.open(diagram.png, name: "Diagram") }
            .help("Double-click to open it larger")
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity)
            .background(Self.paper)
    }

    /// The colour it's drawn on.
    private static let paper = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1) : .white
    })
}

/// What a code block printed, under it.
private struct CodeOutcome: View {
    let outcome: CodeRunner.Outcome
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            FittingScrollView(maxHeight: 320) {
                if outcome.text.contains("| --- |") {
                    MessageMarkdownView(text: outcome.text)
                } else {
                    Text(outcome.text.isEmpty ? "It ran and printed nothing." : outcome.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(outcome.isError ? AppTheme.Colors.statusWarning : outcome.text.isEmpty ? AppTheme.Colors.textTertiary : AppTheme.Colors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HoverIconButton(systemName: "xmark", size: 10, helpText: "Close what it printed", action: close)
        }
        .padding(AppTheme.Spacing.md)
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    /// Whether all of it is there: a diagram is drawn as soon as it is, with
    /// the rest of the answer still coming.
    var isWhole = true
    /// For a page, the style sheets and scripts that are other blocks of its
    /// answer.
    var pageFiles: () -> [String: String] = { [:] }

    @State private var didCopy = false
    @State private var isHovering = false
    @State private var isHoveringSave = false
    /// A diagram, once it's drawn; its code shows until then.
    @State private var diagram: Diagram?
    @State private var showsCode = false
    @State private var outcome: CodeRunner.Outcome?
    @State private var isRunning = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.messageTextSize) private var textSize
    @Environment(\.isTextArriving) private var isTextArriving
    @Environment(\.revealedText) private var revealedText

    /// The coloured code, with the words Find is on marked: a match in code
    /// scrolled to the message but wasn't marked in it.
    private var shownCode: AttributedString {
        var shown = Self.cachedHighlight(code, language: language, isArriving: isTextArriving)
        if let term = revealedText?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty,
           code.localizedStandardContains(term) {
            MessageMarkdownView.mark(&shown, term: term)
        }
        return shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if !language.isEmpty {
                    Text(language.uppercased())
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if currentDiagram != nil, !hasFoundWords {
                    Button { showsCode.toggle() } label: {
                        Label(showsCode ? "Show Diagram" : "Show Code", systemImage: showsCode ? "point.3.connected.trianglepath.dotted" : "curlybraces")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.roomy)
                }
                if !isTextArriving, PageText.isPage(code, language: language) {
                    Button { PagePreviewWindow.show(code, files: pageFiles()) } label: {
                        Label("Preview", systemImage: "eye")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.roomy)
                    .help("See the page running, in a window of its own")
                    Button(action: keepAsApp) {
                        Label("Keep as App", systemImage: "square.grid.2x2")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.roomy)
                    .help("Keep it in Mini Apps, with what you put in it")
                }
                if !isTextArriving, CodeRunner.canRun(code, language: language) {
                    Button(action: run) {
                        Label(isRunning ? "Running…" : "Run", systemImage: "play")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.roomy)
                    .disabled(isRunning)
                    .help("Run it here, without files or internet")
                }
                Button(action: saveToFile) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .background(isHoveringSave ? AppTheme.Colors.hover : Color.clear)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .onHover { isHoveringSave = $0 }
                .help("Save as a file…")
                .accessibilityLabel("Save code as a file")
                Button(action: copyToClipboard) {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12))
                        .foregroundStyle(didCopy ? .green : .secondary)
                        .padding(4)
                        .background(isHovering ? AppTheme.Colors.hover : Color.clear)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
                .help(didCopy ? "Copied" : "Copy code")
                .accessibilityLabel(didCopy ? "Copied" : "Copy code")
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(AppTheme.Colors.codeHeader)

            if let currentDiagram, !showsCode, !hasFoundWords {
                DiagramPicture(diagram: currentDiagram)
            } else {
                codeText
            }
            if let outcome {
                Divider()
                CodeOutcome(outcome: outcome) { self.outcome = nil }
            }
        }
        .background(AppTheme.Colors.codeBackground)
        .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                .stroke(AppTheme.Colors.border, lineWidth: 1)
        )
        .task(id: diagramToDraw) {
            guard let wanted = diagramToDraw else { return }
            let drawn = await DiagramRenderer.shared.diagram(of: wanted.code, dark: wanted.dark)
            if !Task.isCancelled { diagram = drawn }
        }
    }

    private func keepAsApp() {
        MiniAppMaker.shared.wantedCode = MiniApp.merged(PageText.document(for: code), files: pageFiles())
        AppWindows.open(MiniAppsView.windowID)
    }

    private func run() {
        isRunning = true
        Task {
            outcome = await CodeRunner.run(code)
            isRunning = false
        }
    }

    private struct DiagramToDraw: Equatable {
        let code: String
        let dark: Bool
    }

    private var diagramToDraw: DiagramToDraw? {
        guard isWhole, DiagramText.isDiagram(code, language: language) else { return nil }
        return DiagramToDraw(code: code, dark: colorScheme == .dark)
    }

    /// One drawn before is there at once, so a chat scrolled back to doesn't
    /// jump from code to picture.
    private var currentDiagram: Diagram? {
        guard let wanted = diagramToDraw else { return nil }
        return DiagramRenderer.shared.drawn(wanted.code, dark: wanted.dark) ?? diagram
    }

    /// Whether Find is on words in the code, which a picture can't mark.
    private var hasFoundWords: Bool {
        guard let term = revealedText?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty else { return false }
        return code.localizedStandardContains(term)
    }

    private var codeText: some View {
        Text(shownCode)
            .font(.system(size: MessageTextSize.scaled(12, to: textSize), design: .monospaced))
            .foregroundStyle(AppTheme.Colors.textPrimary)
            // Every line of it: a two-line block could show only the
            // first, ending in "…".
            .fixedSize(horizontal: false, vertical: true)
            .padding(AppTheme.Spacing.md)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Colouring a long block isn't free, and it was redone each time the
    /// block's row came back into view.
    private static let highlightCache: NSCache<NSString, Highlighted> = {
        let cache = NSCache<NSString, Highlighted>()
        cache.countLimit = 200
        return cache
    }()

    /// For blocks of an answer still coming in; see
    /// `MessageMarkdownView.arrivingCache`. Large enough to keep the blocks
    /// already finished above the one being written.
    private static let arrivingCache: NSCache<NSString, Highlighted> = {
        let cache = NSCache<NSString, Highlighted>()
        cache.countLimit = 30
        return cache
    }()

    private final class Highlighted {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    static func cachedHighlight(_ code: String, language: String, isArriving: Bool = false) -> AttributedString {
        let key = "\(language)\u{0}\(code)" as NSString
        let cache = isArriving ? arrivingCache : highlightCache
        if let cached = cache.object(forKey: key) { return cached.text }
        let text = highlighted(code, language: language)
        cache.setObject(Highlighted(text), forKey: key)
        return text
    }

    /// `code` with its keywords, strings, comments and numbers coloured,
    /// for the languages `SyntaxHighlighter` knows; plain otherwise.
    static func highlighted(_ code: String, language: String) -> AttributedString {
        guard let grammar = SyntaxHighlighter.grammar(for: language) else { return AttributedString(code) }
        let characters = Array(code)
        var result = AttributedString()
        var position = 0
        for token in SyntaxHighlighter.tokens(in: characters, grammar: grammar) {
            if token.range.lowerBound > position {
                result += AttributedString(String(characters[position..<token.range.lowerBound]))
            }
            var piece = AttributedString(String(characters[token.range]))
            piece.foregroundColor = color(for: token.kind)
            result += piece
            position = token.range.upperBound
        }
        if position < characters.count {
            result += AttributedString(String(characters[position...]))
        }
        return result
    }

    /// System colours, so they hold up on the light and the dark code
    /// background alike.
    private static func color(for kind: SyntaxHighlighter.Kind) -> Color {
        switch kind {
        case .keyword: return Color(nsColor: .systemPurple)
        case .string: return Color(nsColor: .systemRed)
        case .comment: return Color(nsColor: .secondaryLabelColor)
        case .number: return Color(nsColor: .systemBlue)
        case .added: return Color(nsColor: .systemGreen)
        case .removed: return Color(nsColor: .systemRed)
        }
    }

    /// A name to save a block of `language` under: "code.py" for Python,
    /// "Dockerfile" for a Dockerfile, "code.txt" when the language is unknown.
    nonisolated static func suggestedFileName(for language: String) -> String {
        let key = language.trimmingCharacters(in: .whitespaces).lowercased()
        let names: [String: String] = ["dockerfile": "Dockerfile", "makefile": "Makefile", "make": "Makefile"]
        if let name = names[key] { return name }
        let extensions: [String: String] = [
            "swift": "swift", "python": "py", "py": "py", "javascript": "js", "js": "js",
            "typescript": "ts", "ts": "ts", "tsx": "tsx", "jsx": "jsx",
            "shell": "sh", "bash": "sh", "sh": "sh", "zsh": "zsh", "fish": "fish",
            "go": "go", "golang": "go", "rust": "rs", "rs": "rs",
            "c": "c", "h": "h", "cpp": "cpp", "c++": "cpp", "cc": "cpp", "hpp": "hpp",
            "objc": "m", "objective-c": "m", "objectivec": "m", "java": "java",
            "kotlin": "kt", "kt": "kt", "csharp": "cs", "c#": "cs", "cs": "cs",
            "dart": "dart", "php": "php", "sql": "sql", "json": "json",
            "yaml": "yml", "yml": "yml", "toml": "toml", "ini": "ini",
            "html": "html", "xml": "xml", "svg": "svg", "css": "css", "scss": "scss",
            "ruby": "rb", "rb": "rb", "lua": "lua", "markdown": "md", "md": "md",
            "r": "r", "perl": "pl", "scala": "scala", "haskell": "hs", "elixir": "ex",
            "powershell": "ps1", "applescript": "applescript", "csv": "csv", "diff": "diff"
        ]
        return "code." + (extensions[key] ?? "txt")
    }

    private func saveToFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.suggestedFileName(for: language)
        panel.canCreateDirectories = true
        let text = code
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        withAnimation { didCopy = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { didCopy = false }
        }
    }
}
