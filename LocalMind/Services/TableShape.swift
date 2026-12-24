import Foundation

/// Which row of a table has its columns' names, as banks really export them:
/// under a few lines about the account, or nowhere at all.
nonisolated enum TableShape {
    /// The lines above a table, and its rows with the names first.
    static func arranged(_ rows: [[String]]) -> (above: [String], rows: [[String]]) {
        let rows = rows.filter { $0.contains { !isBlank($0) } }
        let filled = rows.prefix(60).map { row in row.lazy.filter { !isBlank($0) }.count }
        guard let widest = filled.max(), widest >= 2 else { return ([], rows) }
        var top = 0
        // The account's lines can be as wide as the table; nothing in them
        // is a day, and the names are right above the first one.
        let dated = rows.prefix(20).firstIndex { row in row.contains { ColumnFigures.isDate($0.trimmingCharacters(in: .whitespaces)) } }
        if let dated, dated > 1, filled[dated - 1] >= 3, filled[dated - 1] * 10 >= widest * 6,
           !rows[dated - 1].contains(where: { $0.contains(where: \.isNumber) }),
           rows[..<(dated - 1)].contains(where: { $0.contains { $0.contains(where: \.isNumber) } }),
           rows.dropFirst(dated).prefix(20).filter({ row in row.contains { ColumnFigures.isDate($0.trimmingCharacters(in: .whitespaces)) } }).count >= 2 {
            top = dated - 1
        } else if widest >= 3, let found = filled.prefix(20).firstIndex(where: { $0 >= 3 && $0 * 10 >= widest * 6 }),
           filled[..<found].allSatisfy({ $0 <= 2 }),
           // Names, where the row above them may lack one of its own.
           !rows[found].contains(where: { $0.contains(where: \.isNumber) && ($0.first?.isNumber == true || ColumnFigures.isDate($0)) }) {
            top = found
        } else if let found = filled.prefix(20).firstIndex(where: { $0 >= 2 }) {
            // A title above it.
            top = found
        }
        // A list of names with a note at its end isn't a title and a table.
        guard rows.count - top >= 2 || top == 0 else { return ([], rows) }
        let above = rows[..<top].map { row in
            row.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: " | ")
        }
        let table = joined(Array(rows[top...]))
        return (above, names(for: table).map { [$0] + table } ?? table)
    }

    /// "Date", "Text" and "Amount", for a table that starts with its first
    /// row. That row was taken for the names: it was left out of the totals,
    /// and they were called "-33,87: total …"
    private static func names(for rows: [[String]]) -> [String]? {
        guard let first = rows.first, first.lazy.filter({ !isBlank($0) }).count >= 2 else { return nil }
        let below = rows.dropFirst().prefix(200)
        func column(_ index: Int) -> [String] { below.compactMap { $0.indices.contains(index) && !isBlank($0[index]) ? $0[index] : nil } }
        let isData = first.indices.contains { index in
            let cell = first[index].trimmingCharacters(in: .whitespaces)
            guard cell.first.map({ $0.isNumber || $0 == "-" || $0 == "+" }) == true else { return false }
            let others = column(index)
            guard !others.isEmpty || rows.count == 1 else { return false }
            // Months across the top have numbers below them.
            if ColumnFigures.isDate(cell) { return others.allSatisfy(ColumnFigures.isDate) }
            return isAmount(cell) && others.allSatisfy(isAmount) && rows.count > 2
        }
        guard isData else { return nil }
        var seen: [String: Int] = [:]
        return (0..<(rows.prefix(200).map(\.count).max() ?? 0)).map { index in
            let cells = (first.indices.contains(index) && !isBlank(first[index]) ? [first[index]] : []) + column(index)
            guard !cells.isEmpty else { return "" }
            // One entry may be without its day.
            let name = cells.filter(ColumnFigures.isDate).count * 10 >= cells.count * 9 ? "Date" : cells.allSatisfy(isAmount) ? "Amount" : "Text"
            seen[name, default: 0] += 1
            return seen[name] == 1 ? name : "\(name) \(seen[name] ?? 1)"
        }
    }

    /// A second line of what an entry is about, in a row that has nothing
    /// else, goes with the entry: the shop's name was in a row without the
    /// amount.
    private static func joined(_ rows: [[String]]) -> [[String]] {
        guard rows.count > 3 else { return rows }
        let hasDates = rows.dropFirst().lazy.filter { row in row.first.map { ColumnFigures.isDate($0.trimmingCharacters(in: .whitespaces)) } == true }.count
        guard hasDates * 3 >= rows.count else { return rows }
        var result: [[String]] = []
        for row in rows {
            let places = row.indices.filter { !isBlank(row[$0]) }
            if places.count == 1, let place = places.first, place > 0, result.count > 1,
               let last = result.last, last.indices.contains(place), !isBlank(last[place]), !isAmount(row[place]) {
                result[result.count - 1][place] += " " + row[place]
            } else {
                result.append(row)
            }
        }
        return result
    }

    private static func isBlank(_ cell: String) -> Bool { cell.allSatisfy(\.isWhitespace) }

    /// With cents, as no column is called.
    private static func isAmount(_ cell: String) -> Bool {
        cell.range(of: #"^\s*[-+]?\d[\d.,' ]*[.,]\d\d\s*$"#, options: .regularExpression) != nil
    }
}
