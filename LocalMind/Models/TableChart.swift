import Foundation

/// A table's number columns, ready to draw: what "Show as Chart" under a
/// table in an answer uses. nil for a table there's nothing to draw of.
nonisolated struct TableChart: Equatable {
    struct Series: Equatable, Identifiable {
        /// Its column, so its colour stays its own whatever else is shown.
        let id: Int
        let name: String
        let unit: String
        /// One for each label; nil where the cell is empty.
        let values: [Double?]
        /// As the table has them, to show beside the marks.
        let texts: [String]
    }

    let labels: [String]
    /// Columns that can share an axis, together: euros with euros. Percent
    /// beside millions would be a flat line along the bottom, so that's a
    /// chart of its own.
    let groups: [[Series]]
    /// Whether the rows follow one another in time.
    let isTimeline: Bool

    static let mostRows = 60
    static let mostSeries = 6

    /// Values worked out by the app, which needn't be read back.
    init?(name: String, labels: [String], values: [Decimal], texts: [String], isTimeline: Bool) {
        guard labels.count == values.count, labels.count == texts.count, labels.count > 1, Set(labels).count == labels.count else { return nil }
        self.labels = labels
        groups = [[Series(id: 0, name: name, unit: "", values: values.map { NSDecimalNumber(decimal: $0).doubleValue }, texts: texts)]]
        self.isTimeline = isTimeline
    }

    /// `rows` with the columns' names first, as `TableExport.rows` gives them.
    init?(rows: [[String]]) {
        guard let header = rows.first, header.count >= 2 else { return nil }
        // A total beside its parts would dwarf them.
        let body = rows.dropFirst().filter { row in row.contains { !$0.isEmpty } && !ColumnFigures.isTotal(row) }
        guard (2...Self.mostRows).contains(body.count) else { return nil }
        let columns = header.indices.map { column in body.map { $0.indices.contains(column) ? $0[column] : "" } }

        // What the rows are called: the first column that isn't their number.
        guard let label = header.indices.first(where: { !Self.isCount(header[$0], columns[$0]) }) else { return nil }
        let names = columns[label]
        guard names.allSatisfy({ !$0.isEmpty }), Set(names).count == names.count else { return nil }

        let series = header.indices.filter { $0 != label && !Self.isCount(header[$0], columns[$0]) }.compactMap { column in
            Self.series(columns[column], name: header[column], id: column)
        }.prefix(Self.mostSeries)
        guard !series.isEmpty else { return nil }

        labels = names
        groups = Self.grouped(Array(series))
        isTimeline = body.count >= 3 && names.allSatisfy(Self.isTime)
    }

    // MARK: - Reading the cells

    /// "#", "No." or "Rank" with 1, 2, 3 under it.
    private static func isCount(_ name: String, _ cells: [String]) -> Bool {
        let numbers = cells.compactMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: ".) "))) }
        guard numbers.count == cells.count, zip(numbers, numbers.dropFirst()).allSatisfy({ $1 - $0 == 1 }) else { return false }
        return ["", "#", "no", "no.", "nr", "nr.", "№", "id", "rank", "number", "position"].contains(name.lowercased())
    }

    private static func series(_ cells: [String], name: String, id: Int) -> Series? {
        let filled = cells.filter { !isBlank($0) }
        guard filled.count >= 2 else { return nil }
        let read = cells.map { isBlank($0) ? nil : parts(of: $0) }
        guard zip(cells, read).allSatisfy({ isBlank($0) || $1 != nil }),
              let decimal = ColumnFigures.decimalMark(of: read.compactMap { $0?.digits }, commaGroups: true) else { return nil }
        // Kilometres and miles can't be told apart by the length of a bar.
        let units = Set(read.compactMap { $0?.unit.lowercased() }).subtracting([""])
        guard units.count <= 1 else { return nil }
        var values: [Double?] = []
        for part in read {
            guard let part else { values.append(nil); continue }
            guard let number = ColumnFigures.number(part.digits, decimal: decimal) else { return nil }
            values.append(NSDecimalNumber(decimal: number).doubleValue * part.scale * (part.isNegative ? -1 : 1))
        }
        // Without a unit in the cells, the name often has it: "Growth (%)".
        let unit = read.compactMap { $0?.unit }.first { !$0.isEmpty }
            ?? name.firstMatchedText(of: #"\(([^()]{1,12})\)\s*$"#) ?? ""
        return Series(id: id, name: name.isEmpty ? "Value" : name, unit: unit, values: values, texts: cells)
    }

    private struct Parts { let digits: String; let scale: Double; let unit: String; let isNegative: Bool }

    private static let shape = try? NSRegularExpression(pattern:
        #"^(?:~|≈|about |approx\.? |ca\. ?)?\s*([-+\x{2212}(]?)\s*(\p{Sc}|[A-Z]{1,3}\p{Sc}|[A-Z]{3}(?=\s?\d))?\s*([-+\x{2212}]?)((?:\d[\d.,'’\x{A0}\x{202F} ]*)?\d)\s*([\p{L}%°²³/·.\p{Sc} ]{0,20})\)?$"#)

    /// "~$1.2 million" as 1.2, a million and dollars.
    private static func parts(of cell: String) -> Parts? {
        let cell = cell.trimmingCharacters(in: .whitespaces)
        guard let match = shape?.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell)) else { return nil }
        func group(_ number: Int) -> String {
            Range(match.range(at: number), in: cell).map { String(cell[$0]) } ?? ""
        }
        var words = group(5).split(separator: " ").map(String.init)
        var scale = 1.0
        if let first = words.first, let factor = scales[first] ?? scales[first.lowercased()].flatMap({ first.count > 1 ? $0 : nil }) {
            scale = factor
            words.removeFirst()
        }
        let sign = group(1) + group(3)
        return Parts(
            digits: group(4), scale: scale, unit: (group(2).isEmpty ? words.joined(separator: " ") : group(2)),
            isNegative: sign.contains("-") || sign.contains("\u{2212}") || (sign.contains("(") && cell.hasSuffix(")"))
        )
    }

    /// A lowercase m is metres.
    private static let scales: [String: Double] = [
        "k": 1e3, "K": 1e3, "thousand": 1e3, "M": 1e6, "mn": 1e6, "mln": 1e6, "million": 1e6, "millions": 1e6,
        "B": 1e9, "bn": 1e9, "billion": 1e9, "billions": 1e9, "T": 1e12, "tn": 1e12, "trillion": 1e12,
        "tsd.": 1e3, "mio.": 1e6, "mio": 1e6, "mrd.": 1e9, "mrd": 1e9, "хил.": 1e3, "млн.": 1e6, "млн": 1e6, "млрд.": 1e9, "млрд": 1e9
    ]

    private static func isBlank(_ cell: String) -> Bool {
        ["", "-", "–", "—", "n/a", "na", "null", "none", "?"].contains(cell.lowercased())
    }

    /// Columns with the same unit, unless one would be too small to see
    /// beside the other.
    private static func grouped(_ series: [Series]) -> [[Series]] {
        var groups: [[Series]] = []
        for one in series {
            let size = largest(one)
            if let place = groups.firstIndex(where: { group in
                let others = group.map(largest).max() ?? 0
                return group[0].unit.lowercased() == one.unit.lowercased()
                    && max(size, others) <= 12 * max(min(size, others), .leastNonzeroMagnitude)
            }) {
                groups[place].append(one)
            } else {
                groups.append([one])
            }
        }
        return groups
    }

    private static func largest(_ series: Series) -> Double { series.values.compactMap { $0.map(abs) }.max() ?? 0 }

    /// A year, a date, a quarter or a month.
    static func isTime(_ label: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespaces)
        if ColumnFigures.isDate(label) { return true }
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let first = words.first, words.count <= 3 else { return false }
        func isYear(_ word: String) -> Bool {
            word.count == 4 && (Int(word).map { (1000...2200).contains($0) } ?? false)
        }
        if words.count == 1, isYear(first) { return true }
        if words.count == 2, isYear(words[0]), isYear(words[1]) { return true }
        // "2026-03"
        if words.count == 2, isYear(words[0]), words[1].count == 2, let month = Int(words[1]), (1...12).contains(month) { return true }
        if ["week", "day", "month", "year", "quarter", "q"].contains(first), words.count == 2, Int(words[1]) != nil { return true }
        if words.contains(where: { $0.count == 2 && $0.first == "q" && "1234".contains($0.last!) }) { return true }
        let isMonth = words.map { ColumnFigures.month(Substring($0)) != nil }
        return isMonth.contains(true) && zip(words, isMonth).allSatisfy { $1 || Int($0) != nil }
    }
}

private extension String {
    nonisolated func firstMatchedText(of pattern: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              let range = Range(match.range(at: 1), in: self) else { return nil }
        return String(self[range])
    }
}
