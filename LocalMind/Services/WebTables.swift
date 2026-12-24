import Foundation

/// The tables of a web page with each row on a line, before its tags go.
///
/// A cell with a line break or a paragraph in it was cut over several lines,
/// a cell without its closing tag ran into the next, and one that spans rows
/// or columns moved all after it under the wrong heading.
nonisolated enum WebTables {
    /// A line of its own that ends a table; two that follow each other
    /// directly would be read as one.
    static let end: Character = "\u{E002}"

    /// Longer than this, a cell is a part of the page, not of a table.
    private static let longestCell = 300

    private static let tag = try? NSRegularExpression(pattern: #"<(/?)(table|tr|td|th)\b[^>]*>"#, options: .caseInsensitive)
    private static let breaks = try? NSRegularExpression(
        pattern: #"</?(?:p|div|br|hr|li|ul|ol|dl|dt|dd|blockquote|center|summary|details)\b[^>]*>"#, options: .caseInsensitive
    )
    private static let partsOfAPage = try? NSRegularExpression(
        pattern: #"<(?:h[1-6]|pre|form|section|article|figure)\b"#, options: .caseInsensitive
    )

    private struct Cell {
        var body: String
        var across: Int
        var down: Int
    }

    private struct Table {
        var start: Int
        var firstRow: Int?
        var holdsATable = false
        var rows: [[Cell]] = []
        var cell: (tag: String, start: Int)?
    }

    /// The page with its tables of figures and facts written out by row. One
    /// that lays out the page, with another table, headings or long text in
    /// it, is left as it is.
    static func written(in html: String) -> String {
        guard let tag, html.range(of: "<table", options: .caseInsensitive) != nil else { return html }
        let source = html as NSString
        var open: [Table] = []
        var found: [(range: NSRange, text: String)] = []

        func endCell(at place: Int) {
            guard let cell = open.last?.cell else { return }
            let body = source.substring(with: NSRange(location: cell.start, length: place - cell.start))
            if open[open.count - 1].rows.isEmpty { open[open.count - 1].rows.append([]) }
            let row = open[open.count - 1].rows.count - 1
            open[open.count - 1].rows[row].append(
                Cell(body: body, across: span("colspan", in: cell.tag), down: span("rowspan", in: cell.tag))
            )
            open[open.count - 1].cell = nil
        }

        for match in tag.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let after = NSMaxRange(match.range)
            let isEnd = match.range(at: 1).length > 0
            switch source.substring(with: match.range(at: 2)).lowercased() {
            case "table" where !isEnd:
                if !open.isEmpty { open[open.count - 1].holdsATable = true }
                open.append(Table(start: match.range.location))
            case "table":
                endCell(at: match.range.location)
                guard let table = open.popLast(), !table.holdsATable, let first = table.firstRow,
                      let rows = lines(of: table.rows) else { continue }
                let opening = source.range(of: ">", range: NSRange(location: table.start, length: first - table.start))
                let caption = source.substring(with: NSRange(location: NSMaxRange(opening), length: first - NSMaxRange(opening)))
                let whole = NSRange(location: table.start, length: after - table.start)
                found.append((whole, "\n\(caption)\n\(rows.joined(separator: "\n"))\n\(end)\n\(end)\n"))
            case "tr":
                guard !open.isEmpty else { continue }
                endCell(at: match.range.location)
                if open[open.count - 1].firstRow == nil { open[open.count - 1].firstRow = match.range.location }
                if !isEnd { open[open.count - 1].rows.append([]) }
            default:
                guard !open.isEmpty else { continue }
                endCell(at: match.range.location)
                if open[open.count - 1].firstRow == nil { open[open.count - 1].firstRow = match.range.location }
                if !isEnd { open[open.count - 1].cell = (source.substring(with: match.range), after) }
            }
        }

        guard !found.isEmpty else { return html }
        var result = ""
        var place = 0
        for table in found {
            result += source.substring(with: NSRange(location: place, length: table.range.location - place)) + table.text
            place = NSMaxRange(table.range)
        }
        return result + source.substring(from: place)
    }

    private static func span(_ name: String, in tag: String) -> Int {
        guard let found = tag.range(of: "(?i)\\b\(name)\\s*=\\s*[\"']?\\s*\\d+", options: .regularExpression) else { return 1 }
        return min(max(Int(tag[found].filter(\.isNumber)) ?? 1, 1), 100)
    }

    /// Nothing for a table that lays out a page.
    private static func lines(of rows: [[Cell]]) -> [String]? {
        guard rows.count > 1 else { return nil }
        var result: [String] = []
        var isWide = false
        // What cells above still take up, by column.
        var above: [Int: (left: Int, text: String)] = [:]
        for row in rows {
            guard !row.isEmpty else { continue }
            var cells: [String] = []
            func addFromAbove() {
                while let taken = above[cells.count] {
                    above[cells.count] = taken.left > 1 ? (taken.left - 1, taken.text) : nil
                    cells.append(taken.text)
                }
            }
            for cell in row {
                addFromAbove()
                guard let text = text(of: cell.body) else { return nil }
                for column in 0..<cell.across {
                    if cell.down > 1 { above[cells.count] = (cell.down - 1, column == 0 && isRepeated(text.plain) ? text.body : "") }
                    cells.append(column == 0 ? text.body : "")
                }
            }
            addFromAbove()
            while let last = cells.last, last.isEmpty { cells.removeLast() }
            guard !cells.isEmpty else { continue }
            isWide = isWide || cells.count > 1
            result.append(cells.joined(separator: " | "))
        }
        return isWide ? result : nil
    }

    private static func text(of body: String) -> (body: String, plain: String)? {
        let whole = NSRange(location: 0, length: (body as NSString).length)
        guard let breaks, partsOfAPage?.firstMatch(in: body, range: whole) == nil else { return nil }
        let line = breaks.stringByReplacingMatches(in: body, range: whole, withTemplate: " ")
            .replacingOccurrences(of: "|", with: "/")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let plain = line.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").trimmingCharacters(in: .whitespaces)
        guard plain.count <= longestCell else { return nil }
        return (plain.isEmpty ? "" : line, plain)
    }

    /// A name or a year beside several rows belongs to each of them; an
    /// amount there would be counted once for every row.
    private static func isRepeated(_ text: String) -> Bool {
        text.contains(where: \.isLetter) || text.range(of: #"^(19|20)\d\d$"#, options: .regularExpression) != nil
    }
}
