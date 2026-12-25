import Foundation

/// Cards someone has already: a list saved from Anki or Quizlet, two columns
/// copied from a spreadsheet, or lines like "la abeja - the bee".
nonisolated extension StudyCards {
    static func list(_ text: String) -> [StudyCard] {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // "#separator:tab", as Anki writes over its cards.
        let lines = text.components(separatedBy: "\n")
        let start = lines.prefix { $0.hasPrefix("#") && $0.contains(":") }
        let said = start.first { $0.lowercased().hasPrefix("#separator:") }.map { $0.dropFirst(11).trimmingCharacters(in: .whitespaces).lowercased() }
        // Anki's own columns, its deck's name among them.
        let skipped = Set(start.compactMap { line -> Int? in
            guard line.contains(" column:"), let number = line.split(separator: ":").last else { return nil }
            return Int(number.trimmingCharacters(in: .whitespaces)).map { $0 - 1 }
        })
        let body = lines.dropFirst(start.count).joined(separator: "\n")
        let marks: [Character: String] = ["\t": "tab", ";": "semicolon", ",": "comma", "|": "pipe"]
        let named = marks.first { $0.value == said || String($0.key) == said }?.key

        var pairs: [(String, String)] = []
        if let mark = named ?? ["\t", ";"].first(where: { isColumns(body, by: $0) }) {
            pairs = columns(body, by: mark, without: skipped)
        } else if !read(body).isEmpty {
            // "Q: … A: …", a Markdown table and the like.
            return read(body)
        } else if let dash = [" - ", " – ", " — ", " = ", " : ", ": "].first(where: { isLines(body, with: $0) }) {
            pairs = body.components(separatedBy: "\n").compactMap { line in
                line.range(of: dash).map { (String(line[..<$0.lowerBound]), String(line[$0.upperBound...])) }
            }
        } else if isColumns(body, by: ",") {
            pairs = columns(body, by: ",", without: skipped)
        }
        // The columns' own names aren't a card.
        let heads: Set<String> = ["front", "question", "term", "word", "q"]
        if let first = pairs.first, heads.contains(plain(first.0).lowercased()), pairs.count > 1 { pairs.removeFirst() }
        var seen = Set<String>()
        return pairs.compactMap { front, back in
            let front = plain(front), back = plain(back)
            guard !front.isEmpty, !back.isEmpty, seen.insert(front.lowercased() + "\t" + back.lowercased()).inserted else { return nil }
            return StudyCard(front: front, back: back)
        }
    }

    private static func isLines(_ text: String, with mark: String) -> Bool {
        let lines = text.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        return !lines.isEmpty && lines.count { $0.contains(mark) } * 10 >= lines.count * 8
    }

    private static func isColumns(_ text: String, by mark: Character) -> Bool {
        let rows = rows(text, by: mark)
        return !rows.isEmpty && rows.count { $0.count > 1 } * 10 >= rows.count * 8
    }

    private static func columns(_ text: String, by mark: Character, without skipped: Set<Int>) -> [(String, String)] {
        rows(text, by: mark).compactMap { cells in
            let cells = cells.enumerated().filter { !skipped.contains($0.offset) }.map(\.element)
            return cells.count > 1 ? (cells[0], cells[1]) : nil
        }
    }

    /// Rows of cells, where one in quotes may hold the mark and line breaks.
    private static func rows(_ text: String, by mark: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = [], cell = ""
        var isQuoted = false
        let characters = Array(text)
        var place = 0
        func endRow() {
            row.append(cell)
            if row.contains(where: { !$0.allSatisfy(\.isWhitespace) }) { rows.append(row) }
            (row, cell) = ([], "")
        }
        while place < characters.count {
            let character = characters[place]
            if isQuoted {
                if character != "\"" {
                    cell.append(character)
                } else if place + 1 < characters.count, characters[place + 1] == "\"" {
                    cell.append("\"")
                    place += 1
                } else {
                    isQuoted = false
                }
            } else if character == "\"", cell.isEmpty {
                isQuoted = true
            } else if character == mark {
                row.append(cell)
                cell = ""
            } else if character == "\n" {
                endRow()
            } else {
                cell.append(character)
            }
            place += 1
        }
        endRow()
        return rows
    }

    private static let tag = try! NSRegularExpression(pattern: #"</?(?:b|i|u|em|strong|div|p|span|font|sub|sup|img|ul|ol|li|a)\b[^<>]*>"#, options: .caseInsensitive)
    private static let lineBreak = try! NSRegularExpression(pattern: #"<br\s*/?>|</(?:div|p|li)>\s*(?=\S)"#, options: .caseInsensitive)
    /// "[sound:bee.mp3]", as Anki has it.
    private static let sound = try! NSRegularExpression(pattern: #"\[sound:[^\]]*\]"#)

    private static func plain(_ text: String) -> String {
        var text = ReplyText.replacing(lineBreak, in: text, with: "\n")
        text = ReplyText.replacing(sound, in: ReplyText.replacing(tag, in: text, with: ""), with: "")
        for (name, mark) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: name, with: mark)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
