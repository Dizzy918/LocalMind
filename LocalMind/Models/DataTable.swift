import Foundation

/// A table from a file, to look through and add up. The app does the sums:
/// a model asked for a total of two hundred rows makes one up.
nonisolated struct DataTable: Sendable {
    enum Kind: Sendable { case text, number, date }

    struct Column: Sendable, Identifiable {
        let id: Int
        let name: String
        let kind: Kind
        /// For numbers, by row.
        let numbers: [Decimal?]
        /// "2026-03-14" for dates, by row; empty where the cell is.
        let days: [String]
        /// Years, IDs and running balances aren't there to be added up.
        let isLabel: Bool
        /// Whether its numbers are written with cents.
        var hasCents: Bool {
            var isAny = false
            for number in numbers.lazy.compactMap({ $0 }) where number.exponent < 0 {
                guard number.exponent >= -2 else { return false }
                isAny = true
            }
            return isAny
        }
    }

    let name: String
    let columns: [Column]
    let rows: [[String]]
    /// The column that says which of several currencies an amount is in.
    let currency: Int?

    /// `counted` are the columns a file was read to have numbers in: whether
    /// 1,200 is a thousand was only known then. Nil when nobody looked.
    init(name: String, header: [String], rows all: [[String]], counted: Set<String>? = nil) {
        self.name = name
        let width = max(header.count, 1)
        // A row of totals would count everything twice.
        let rows = ColumnFigures.withoutTotals(all.filter { row in row.contains { !$0.isEmpty } }).map { row in
            Array(row.prefix(width)) + Array(repeating: "", count: max(0, width - row.count))
        }
        self.rows = rows
        currency = (0..<width).first { index in ColumnFigures.currencies(in: [rows.map { $0[index] }]) != nil }
        columns = (0..<width).map { index in
            let title = header.indices.contains(index) ? header[index].trimmingCharacters(in: .whitespaces) : ""
            let name = title.isEmpty ? "Column \(index + 1)" : title
            let cells = rows.map { $0[index] }
            if let days = ColumnFigures.days(in: cells) {
                return Column(id: index, name: name, kind: .date, numbers: [], days: days, isLabel: true)
            }
            if let numbers = Self.numbers(in: cells, commaGroups: counted?.contains(name) ?? false) {
                // Percentages don't add up to anything.
                let isLabel = ColumnFigures.isLabel(name, numbers) || cells.contains { $0.contains("%") }
                return Column(id: index, name: name, kind: .number, numbers: numbers, days: [], isLabel: isLabel)
            }
            return Column(id: index, name: name, kind: .text, numbers: [], days: [], isLabel: true)
        }
    }

    /// One or two numbers are too few for a file's totals, but a short table
    /// in an answer is there to be asked about too.
    private static func numbers(in cells: [String], commaGroups: Bool) -> [Decimal?]? {
        if let numbers = ColumnFigures.values(in: cells, commaGroups: commaGroups) { return numbers }
        guard cells.count < ColumnFigures.fewestValues * 2 else { return nil }
        let repeated = Array(repeating: cells, count: ColumnFigures.fewestValues).flatMap { $0 }
        return ColumnFigures.values(in: repeated, commaGroups: commaGroups).map { Array($0.prefix(cells.count)) }
    }

    /// A table out of a file's text; nil when there's only part of it.
    init?(_ table: TableQuestions.Table, file: String) {
        var header = table.header
        var rows = table.rows
        // A title above the columns' names was taken for them.
        while header.filter({ !$0.isEmpty }).count < 2, let next = rows.first, next.filter({ !$0.isEmpty }).count > 1 {
            header = next
            rows.removeFirst()
        }
        self.init(name: table.name.isEmpty ? file : table.name, header: header, rows: rows, counted: table.counted)
        guard !header.isEmpty, !self.rows.isEmpty, table.expected == nil || table.expected == self.rows.count else { return nil }
    }

    /// Something to try the window on: half a year of a made-up household.
    static func example() -> DataTable {
        let shops: [(name: String, category: String, cost: Int, every: Int)] = [
            ("Rent", "Home", 78_000, 30), ("Green Grocer", "Food", 3_240, 4), ("Corner Bakery", "Food", 680, 6),
            ("City Trains", "Travel", 2_150, 9), ("Trattoria Nove", "Eating out", 4_475, 11), ("Book Nook", "Fun", 1_899, 23),
            ("Power & Light", "Home", 6_420, 31), ("Film House", "Fun", 1_250, 17), ("Pharmacy", "Health", 1_135, 26),
        ]
        var rows: [[String]] = []
        for day in 0..<181 {
            var left = day
            let month = [31, 28, 31, 30, 31, 30].enumerated().first { left -= $0.element; return left < 0 }
            guard let month else { break }
            let date = "2026-0\(month.offset + 1)-" + (left + month.element + 1 < 10 ? "0" : "") + "\(left + month.element + 1)"
            for (index, shop) in shops.enumerated() where day % shop.every == index % shop.every {
                // A little different each time, but for the rent.
                let cents = index == 0 ? shop.cost : shop.cost + (day * 37 + index * 113) % 900 - 300
                rows.append([date, shop.name, shop.category, "\(cents / 100)." + (cents % 100 < 10 ? "0" : "") + "\(cents % 100)"])
            }
        }
        return DataTable(name: "Example", header: ["Date", "Shop", "Category", "Amount"], rows: rows)
    }

    /// The columns there are totals of.
    var measures: [Column] { columns.filter { $0.kind == .number && !$0.isLabel } }

    /// What the table is best shown by at first: a date, or the names that
    /// come back most.
    var bestGroup: Column? {
        func different(_ column: Column) -> Int { Set(rows.lazy.map { $0[column.id].lowercased() }).count }
        if let date = columns.first(where: { $0.kind == .date }) { return date }
        // Of a short one, each row by its name; of a long one, that's a list.
        let most = rows.count <= 30 ? rows.count : rows.count / 2
        var best: (column: Column, count: Int)?
        for column in columns where column.kind == .text {
            let count = different(column)
            if count > 1, count <= most, count < best?.count ?? .max { best = (column, count) }
        }
        if let best { return best.column }
        // "Year"
        return rows.count <= 30 ? columns.first { $0.kind == .number && $0.isLabel && Set($0.numbers).count == rows.count } : nil
    }

    /// For pasting or a file; `mark` is a tab or a comma.
    static func separated(_ rows: [[String]], by mark: String) -> String {
        rows.map { row in
            row.map { cell in
                // A line break in a cell began a new row where it was pasted.
                if mark == "\t" { return cell.split { $0.isNewline || $0 == "\t" }.joined(separator: " ") }
                return mark == "," && cell.contains { ",;\"".contains($0) || $0.isNewline }
                    ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: mark)
        }.joined(separator: "\n") + "\n"
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What's asked of a table.
nonisolated struct DataQuery: Equatable, Sendable {
    enum Measure: String, CaseIterable, Sendable { case rows, total, average, smallest, largest }
    enum Part: String, CaseIterable, Sendable { case day, month, year }
    enum Test: String, CaseIterable, Sendable { case has, hasNot = "has not", `is`, isNot = "is not", above, below, from, upTo = "up to" }

    struct Condition: Equatable, Hashable, Sendable {
        var column: Int
        var test: Test
        var value: String
    }

    var measure = Measure.rows
    /// The number column it's of; none for rows.
    var of: Int?
    var by: Int?
    /// How finely dates are told apart.
    var part = Part.month
    var conditions: [Condition] = []
    /// Words that have to be somewhere in the row.
    var search = ""
}

nonisolated struct DataAnswer: Equatable, Sendable {
    struct Group: Equatable, Sendable, Identifiable {
        /// "2026-03" for March; the name itself for others.
        var id: String
        var name: String
        var value: Decimal
        var rows: Int
    }

    /// The rows it's from, in the file's order.
    var rows: [Int] = []
    /// Nil when there's nothing to work it out from.
    var value: Decimal?
    /// The row that has the smallest or largest.
    var found: Int?
    var groups: [Group] = []
    /// Each currency by itself where there are several: euros and dollars
    /// were added up as if they were the same. `value` is nil then.
    var currencies: [Group] = []

    /// Rounded for reading, with the thousands apart. Money keeps its cents:
    /// 1,532.70 read as "1,532.7".
    static func text(_ value: Decimal, cents: Bool = false, locale: Locale = .current) -> String {
        value.formatted(.number.precision(.fractionLength(cents ? 2...2 : 0...2)).locale(locale))
    }

    /// "Mar 2026" for "2026-03"; days leave out the year when it's the same
    /// for all.
    static func periodName(_ id: String, showsYear: Bool, locale: Locale = .current) -> String {
        let parts = id.split(separator: "-").compactMap { Int($0) }
        guard parts.count > 1, let utc = TimeZone(identifier: "UTC") else { return id }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts.count > 2 ? parts[2] : 1)) else { return id }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: utc).month(.abbreviated)
        if parts.count > 2 { style = style.day() }
        if showsYear { style = style.year() }
        return date.formatted(style)
    }
}

nonisolated extension DataTable {
    /// The rows a query is about.
    func matching(_ query: DataQuery) -> [Int] {
        let words = Self.folded(query.search).split(whereSeparator: \.isWhitespace).map(String.init)
        var found = Array(rows.indices)
        var isDone = Array(repeating: false, count: query.conditions.count)
        for (index, condition) in query.conditions.enumerated() where columns.indices.contains(condition.column) && !isDone[index] {
            // "Food" and "Fun" are either: no row is both.
            let either = query.conditions.indices.filter { $0 >= index && isAlternative(query.conditions[$0], to: condition) }
            guard either.count > 1 else {
                found = narrowed(found, by: condition)
                continue
            }
            for one in either { isDone[one] = true }
            let any = either.reduce(into: Set<Int>()) { $0.formUnion(narrowed(found, by: query.conditions[$1])) }
            found = found.filter(any.contains)
        }
        guard !words.isEmpty else { return found }
        return found.filter { row in
            let cells = rows[row].map(Self.folded)
            return words.allSatisfy { word in cells.contains { $0.contains(word) } }
        }
    }

    /// Whether two conditions name values of one column, of which a row has
    /// one. "2026" and "March" aren't: that's March of 2026.
    func isAlternative(_ one: DataQuery.Condition, to other: DataQuery.Condition) -> Bool {
        guard one.column == other.column, columns.indices.contains(one.column),
              [.is, .has].contains(one.test), [.is, .has].contains(other.test) else { return false }
        return columns[one.column].kind != .date || Self.period(one.value)?.count == Self.period(other.value)?.count
    }

    /// Whether a condition can be looked up as it's meant: "above" is for
    /// what has an order.
    func isUsable(_ condition: DataQuery.Condition) -> Bool {
        guard columns.indices.contains(condition.column) else { return false }
        let isOrder = [.above, .below, .from, .upTo].contains(condition.test)
        switch columns[condition.column].kind {
        case .text: return !isOrder
        case .number: return !isOrder || Self.amount(condition.value) != nil
        case .date: return Self.period(condition.value) != nil
        }
    }

    /// "1,000", "€50" or "50 euros" as a number.
    static func amount(_ text: String) -> Decimal? {
        func read(_ text: String) -> Decimal? { ColumnFigures.number(text, decimal: ColumnFigures.decimalMark(of: [text], commaGroups: true) ?? ".") }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = read(text) { return number }
        guard let digits = text.range(of: #"^\D{0,4}?-?\d[\d.,]*(?=$|\s?\p{L}+$)"#, options: .regularExpression) else { return nil }
        return read(String(text[digits]).trimmingCharacters(in: CharacterSet(charactersIn: ".,")))
    }

    private func narrowed(_ found: [Int], by condition: DataQuery.Condition) -> [Int] {
        let column = columns[condition.column]
        let isNot = condition.test == .isNot || condition.test == .hasNot
        switch column.kind {
        case .date:
            guard let asked = Self.period(condition.value) else { return textual(found, by: condition) }
            return found.filter { row in
                let day = column.days[row]
                guard !day.isEmpty else { return isNot }
                let part = asked.count == 2 ? String(day.dropFirst(5).prefix(2)) : String(day.prefix(asked.count))
                switch condition.test {
                case .above: return part > asked
                case .below: return part < asked
                case .from: return part >= asked
                case .upTo: return part <= asked
                default: return (part == asked) != isNot
                }
            }
        case .number:
            // As one of its cells has it: whether "1.200" is a thousand is
            // known from the whole column.
            let cell = rows.indices.first { rows[$0][column.id] == condition.value && column.numbers[$0] != nil }
            guard let asked = cell.flatMap({ column.numbers[$0] }) ?? Self.amount(condition.value) else { return textual(found, by: condition) }
            return found.filter { row in
                guard let number = column.numbers[row] else { return isNot }
                switch condition.test {
                case .above: return number > asked
                case .below: return number < asked
                case .from: return number >= asked
                case .upTo: return number <= asked
                default: return (number == asked) != isNot
                }
            }
        case .text: return textual(found, by: condition)
        }
    }

    private func textual(_ found: [Int], by condition: DataQuery.Condition) -> [Int] {
        let asked = Self.folded(condition.value)
        let isNot = condition.test == .isNot || condition.test == .hasNot
        func isIt(_ row: Int, whole: Bool) -> Bool {
            let cell = Self.folded(rows[row][condition.column])
            return whole ? cell == asked : cell.contains(asked)
        }
        // "is Lidl" where the bank writes "LIDL 0423": it's in there.
        let whole = (condition.test == .is || condition.test == .isNot) && rows.indices.contains { isIt($0, whole: true) }
        return found.filter { isIt($0, whole: whole) != isNot }
    }

    /// "2026", "2026-03", "2026-03-14" or "03" of "March 2026", "14.03.2026",
    /// "march" and the like.
    static func period(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: #"^\d{4}(-(0[1-9]|1[0-2])(-\d{2})?)?$"#, options: .regularExpression) != nil { return text }
        if let day = ColumnFigures.days(in: [text])?.first, !day.isEmpty { return day }
        let words = text.split { !$0.isLetter && !$0.isNumber }
        guard words.count <= 2, let month = words.lazy.compactMap({ ColumnFigures.month($0) }).first else { return nil }
        let number = (month < 10 ? "0" : "") + "\(month)"
        guard words.count == 2 else { return number }
        return words.first { $0.count == 4 && Int($0) != nil }.map { "\($0)-\(number)" }
    }

    func answer(_ query: DataQuery) -> DataAnswer {
        let matching = matching(query)
        var answer = DataAnswer(rows: matching)
        let numbers = query.measure == .rows ? nil : query.of.flatMap { columns.indices.contains($0) && columns[$0].kind == .number ? columns[$0].numbers : nil }
        if query.measure != .rows, numbers == nil { return answer }

        func worked(_ rows: [Int]) -> (value: Decimal, row: Int?)? {
            guard let numbers else { return (Decimal(rows.count), nil) }
            let found = rows.compactMap { row in numbers[row].map { (value: $0, row: row) } }
            guard let first = found.first else { return nil }
            switch query.measure {
            case .rows: return (Decimal(rows.count), nil)
            case .total: return (found.reduce(0) { $0 + $1.value }, nil)
            case .average: return (found.reduce(0) { $0 + $1.value } / Decimal(found.count), nil)
            case .smallest: return found.reduce(first) { $1.value < $0.value ? $1 : $0 }
            case .largest: return found.reduce(first) { $1.value > $0.value ? $1 : $0 }
            }
        }
        if let currency, let of = query.of, numbers != nil, !ColumnFigures.isConverted(columns[of].name, among: rows.map { $0[currency] }) {
            let each = Dictionary(grouping: matching) { rows[$0][currency] }.compactMap { name, rows in
                worked(rows).map { DataAnswer.Group(id: name, name: name, value: $0.value, rows: rows.count) }
            }
            if each.count > 1 {
                answer.currencies = each.sorted { $0.rows != $1.rows ? $0.rows > $1.rows : $0.id < $1.id }
                return answer
            }
        }
        let whole = worked(matching)
        answer.value = whole?.value
        answer.found = whole?.row

        guard let by = query.by, columns.indices.contains(by) else { return answer }
        let column = columns[by]
        var members: [String: [Int]] = [:]
        var names: [String: String] = [:]
        for row in matching {
            let key: String, name: String
            if column.kind == .date {
                key = String(column.days[row].prefix(query.part == .year ? 4 : query.part == .month ? 7 : 10))
                name = key
            } else {
                name = rows[row][by].trimmingCharacters(in: .whitespacesAndNewlines)
                key = Self.folded(name)
            }
            members[key, default: []].append(row)
            if names[key] == nil { names[key] = name.isEmpty ? "(empty)" : name }
        }
        let isBelow = query.measure == .smallest || (query.measure != .largest && (whole?.value ?? 0) < 0)
        answer.groups = members.compactMap { key, rows in
            worked(rows).map { DataAnswer.Group(id: key, name: names[key] ?? key, value: $0.value, rows: rows.count) }
        }.sorted {
            if column.kind == .date { return $0.id < $1.id }
            // Years go one after another.
            if column.kind == .number, let one = Double($0.id), let other = Double($1.id) { return one < other }
            guard $0.value != $1.value else { return $0.id < $1.id }
            // The biggest expense leads where money going out is below zero.
            return isBelow ? $0.value < $1.value : $0.value > $1.value
        }
        return answer
    }

    /// Which has the most, for "Which shop has the largest total?": the sum
    /// of them all was all that stood there in large.
    func leader(of query: DataQuery, in answer: DataAnswer) -> DataAnswer.Group? {
        let groups = answer.groups.filter { !$0.id.isEmpty }
        // An average or the largest of each can be as telling as a total.
        guard groups.count > 1, let first = groups.first else { return nil }
        let isBelow = query.measure == .smallest || (query.measure != .largest && (answer.value ?? 0) < 0)
        let best = groups.dropFirst().reduce(first) { (isBelow ? $1.value < $0.value : $1.value > $0.value) ? $1 : $0 }
        return groups.filter { $0.value == best.value }.count == 1 ? best : nil
    }

    /// The query for what's in one group: March day by day, or Food month by
    /// month. nil for rows that have nothing there, which can't be asked for.
    func looking(into group: DataAnswer.Group, of query: DataQuery) -> DataQuery? {
        guard let by = query.by, columns.indices.contains(by), !group.id.isEmpty else { return nil }
        let isDate = columns[by].kind == .date
        var closer = query
        // "Food or Fun" becomes Food, and 2026 March of it.
        closer.conditions.removeAll { condition in
            guard condition.column == by, [.is, .has].contains(condition.test) else { return false }
            return !isDate || Self.period(condition.value).map { group.id.hasPrefix($0) } == true
        }
        closer.conditions.append(.init(column: by, test: .is, value: isDate ? group.id : group.name))
        if isDate, query.part != .day {
            closer.part = query.part == .year ? .month : .day
        } else {
            // One bar says no more than the figure over it.
            let taken = Set(closer.conditions.filter { $0.test == .is }.map(\.column))
            let next = columns.first { $0.kind == .date && !taken.contains($0.id) }
                ?? columns.first { $0.kind == .text && !taken.contains($0.id) && $0.id != currency }
            closer.by = next?.id
        }
        return closer == query ? nil : closer
    }

    /// The figure of each group, to paste into a spreadsheet.
    func summary(of query: DataQuery, in answer: DataAnswer, locale: Locale = .current) -> [[String]] {
        guard let by = query.by, columns.indices.contains(by) else { return [] }
        let cents = query.measure != .rows && query.of.map { columns.indices.contains($0) && columns[$0].hasCents } == true
        let style = Decimal.FormatStyle.number.precision(.fractionLength(cents ? 2...2 : 0...2)).grouping(.never).locale(locale)
        var plain = query
        plain.by = nil
        return [[columns[by].name, title(of: plain)]] + answer.groups.map { [columns[by].kind == .date ? $0.id : $0.name, $0.value.formatted(style)] }
    }

    /// "Total Amount by Category"
    func title(of query: DataQuery) -> String {
        let what = query.measure == .rows ? "Rows" : query.measure.rawValue.capitalized + (query.of.map { " " + columns[$0].name } ?? "")
        guard let by = query.by, columns.indices.contains(by) else { return what }
        return "\(what) by \(columns[by].kind == .date ? query.part.rawValue : columns[by].name)"
    }
}

/// Has a model say what's to be worked out, and never the result.
nonisolated enum DataQuestion {
    static let instructions = "You turn a question about a table into a few lines that say what to look up. The app works out the answer from them. Reply with only the lines, in the format asked for."

    /// `earlier` is what was asked before, for "And in April?"
    static func prompt(_ question: String, about table: DataTable, after earlier: (question: String, query: DataQuery)? = nil, today: Date = Date()) -> String {
        let columns = table.columns.map { column -> String in
            let cells = table.rows.lazy.map { $0[column.id] }.filter { !$0.isEmpty }
            switch column.kind {
            case .date:
                let days = column.days.filter { !$0.isEmpty }
                return "- \(column.name): dates, \(days.min() ?? "") to \(days.max() ?? "")"
            case .number:
                let values = column.numbers.compactMap { $0 }
                let note = (values.min() ?? 0) < 0 && (values.max() ?? 0) > 0 ? "; what goes out is below zero, what comes in above, so the largest expense is the smallest number" : ""
                return "- \(column.name): numbers, \(ColumnFigures.text(values.min() ?? 0)) to \(ColumnFigures.text(values.max() ?? 0))\(note)"
            case .text:
                var counts: [String: Int] = [:]
                for cell in cells { counts[String(cell.prefix(40)), default: 0] += 1 }
                let common = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(15).map(\.key)
                return "- \(column.name): words, such as \(common.joined(separator: "; "))"
            }
        }.joined(separator: "\n")
        let day = today.formatted(.iso8601.year().month().day())
        var before = ""
        if let earlier, isFollowUp(question) {
            before = """


            It follows this question: \(earlier.question)
            which was looked up with:
            \(lines(for: earlier.query, about: table))
            Keep what still holds and change what the new question changes.
            """
        }
        return """
        A table has these columns:
        \(columns)

        Today is \(day). The question: \(question)\(before)

        Say what to look up in these lines:
        SHOW: rows, or total, average, smallest or largest of a number column
        BY: the column to break it down by; for dates add (day), (month) or (year); or none
        WHERE: a column, then has, has not, is, is not, above, below, from or up to, then one value. One line for each condition; none if it's about all rows

        Example:
        SHOW: total of Price
        BY: Sold on (month)
        WHERE: City is Paris
        WHERE: Sold on from 2025-06
        """
    }

    /// A few words that don't say what they ask for.
    static func isFollowUp(_ question: String) -> Bool {
        question.split(whereSeparator: \.isWhitespace).count <= 7 && !TableQuestions.asksForFigures(question)
    }

    /// A query as a model writes it.
    static func lines(for query: DataQuery, about table: DataTable) -> String {
        func name(_ index: Int?) -> String? { index.flatMap { table.columns.indices.contains($0) ? table.columns[$0].name : nil } }
        var lines = ["SHOW: " + (query.measure == .rows ? "rows" : query.measure.rawValue + (name(query.of).map { " of " + $0 } ?? ""))]
        if let by = query.by, let name = name(by) {
            lines.append("BY: " + name + (table.columns[by].kind == .date ? " (\(query.part.rawValue))" : ""))
        } else {
            lines.append("BY: none")
        }
        for condition in query.conditions {
            guard let name = name(condition.column) else { continue }
            lines.append("WHERE: \(name) \(condition.test.rawValue) \(condition.value)")
        }
        return lines.joined(separator: "\n")
    }

    /// Nil when the reply says nothing that can be looked up.
    static func read(_ reply: String, for table: DataTable) -> DataQuery? {
        var query = DataQuery()
        var isUnderstood = false
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t*-`>•"))
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].uppercased().filter(\.isLetter)
            let text = String(line[line.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t*`\"“”"))
            let lowered = text.lowercased()
            switch key {
            case "SHOW":
                guard let measure = measures.first(where: { lowered.hasPrefix($0.word) })?.measure else { continue }
                isUnderstood = true
                // "total rows" is how many there are.
                let counted = lowered.split { !$0.isLetter }.dropFirst().filter { !["of", "the", "number", "all"].contains($0) }
                if ["row", "rows", "count"].contains(counted.first ?? "") && counted.count == 1 {
                    query.measure = .rows
                    continue
                }
                query.measure = measure
                guard measure != .rows else { continue }
                let rest = text.split(separator: " ").dropFirst().drop { ["of", "the"].contains($0.lowercased()) }.joined(separator: " ")
                query.of = column(rest, in: table.columns.filter { $0.kind == .number }) ?? (table.measures.count == 1 ? table.measures[0].id : nil)
                if query.of == nil { return nil }
            case "BY":
                var name = text
                if let bracket = text.lastIndex(of: "(") {
                    let part = text[text.index(after: bracket)...].lowercased().filter(\.isLetter)
                    if let part = DataQuery.Part(rawValue: part) {
                        query.part = part
                        name = String(text[..<bracket])
                    }
                }
                guard !["none", "nothing", "", "-"].contains(lowered) else { continue }
                query.by = column(name, in: table.columns)
                if query.by == nil, let part = DataQuery.Part(rawValue: lowered), let date = table.columns.first(where: { $0.kind == .date }) {
                    query.by = date.id
                    query.part = part
                }
                isUnderstood = isUnderstood || query.by != nil
            case "WHERE", "AND":
                guard !isAll(lowered) else { continue }
                // Without one of its conditions a total is of the wrong rows,
                // and nothing shows that it is.
                guard let found = conditions(text, in: table) else { return nil }
                for condition in found where !query.conditions.contains(condition) { query.conditions.append(condition) }
                isUnderstood = true
            default: continue
            }
        }
        return isUnderstood ? query : nil
    }

    private static let measures: [(word: String, measure: DataQuery.Measure)] = [
        ("total", .total), ("sum", .total), ("average", .average), ("mean", .average),
        ("smallest", .smallest), ("min", .smallest), ("lowest", .smallest),
        ("largest", .largest), ("max", .largest), ("biggest", .largest), ("highest", .largest),
        ("row", .rows), ("count", .rows), ("number of", .rows),
    ]

    private static let tests: [(words: String, test: DataQuery.Test)] = [
        ("does not contain", .hasNot), ("doesn't contain", .hasNot), ("is not", .isNot), ("has not", .hasNot), ("not has", .hasNot), ("contains", .has),
        ("is greater than or equal to", .from), ("is less than or equal to", .upTo),
        ("greater than or equal to", .from), ("less than or equal to", .upTo), ("is at least", .from), ("is at most", .upTo), ("at least", .from), ("at most", .upTo),
        ("is on or after", .from), ("is on or before", .upTo), ("on or after", .from), ("on or before", .upTo), ("is from", .from), ("is up to", .upTo),
        ("is greater than", .above), ("is less than", .below), ("is above", .above), ("is below", .below), ("is after", .above), ("is before", .below),
        ("greater than", .above), ("less than", .below), ("above", .above), ("below", .below), ("after", .above), ("before", .below),
        ("up to", .upTo), ("until", .upTo), ("from", .from), ("since", .from), ("has", .has), ("is", .is),
        (">=", .from), ("<=", .upTo), ("≥", .from), ("≤", .upTo), ("!=", .isNot), ("==", .is), (">", .above), ("<", .below), ("=", .is),
    ]

    private static let quotes = CharacterSet(charactersIn: " \t\"'“”`*[]")

    /// "none", and "all rows" said another way.
    private static func isAll(_ lowered: String) -> Bool {
        let first = lowered.split { !$0.isLetter && !$0.isNumber }.first
        return first.map { ["none", "nothing", "n", "all", "any", "no"].contains($0) && !lowered.contains(" is ") && !lowered.contains(" has ") } ?? true
    }

    /// What a line asks for; nil when a part of it can't be looked up.
    private static func conditions(_ text: String, in table: DataTable) -> [DataQuery.Condition]? {
        // "City is Paris and Price above 20" on one line.
        for place in places(of: " and ", in: text) {
            let rest = String(text[place.upperBound...])
            guard named(rest, in: table) != nil, let first = conditions(String(text[..<place.lowerBound]), in: table),
                  let second = conditions(rest, in: table) else { continue }
            return first + second
        }
        guard let (column, rest) = named(text, in: table) else { return nil }
        let lowered = rest.lowercased()
        // "between 10 and 20", "from March to May"
        for (opening, middle) in [("is between ", " and "), ("between ", " and "), ("is from ", " to "), ("from ", " to "), ("is from ", " up to "), ("from ", " up to ")] {
            guard lowered.hasPrefix(opening), let place = places(of: middle, in: rest).first else { continue }
            let ends = [String(rest[..<place.lowerBound].dropFirst(opening.count)), String(rest[place.upperBound...])].map { $0.trimmingCharacters(in: quotes) }
            let both = [DataQuery.Condition(column: column.id, test: .from, value: ends[0]), DataQuery.Condition(column: column.id, test: .upTo, value: ends[1])]
            if both.allSatisfy(table.isUsable) { return both }
        }
        for (words, test) in tests where lowered.hasPrefix(words) {
            let after = rest.dropFirst(words.count)
            // "island" isn't "is".
            if words.last?.isLetter == true, after.first?.isLetter == true { continue }
            let value = after.trimmingCharacters(in: quotes.union(CharacterSet(charactersIn: ":=")))
            guard !value.isEmpty, !["none", "any", "anything"].contains(value.lowercased()) else { return nil }
            let whole = DataQuery.Condition(column: column.id, test: test, value: value)
            if let several = several(whole, in: table) { return several }
            return table.isUsable(whole) ? [whole] : nil
        }
        return nil
    }

    /// The column a line begins with, and what comes after it. The longest
    /// name: "Date paid" before "Date".
    private static func named(_ text: String, in table: DataTable) -> (column: DataTable.Column, rest: String)? {
        let text = text.trimmingCharacters(in: quotes)
        let folded = DataTable.folded(text)
        for column in table.columns.sorted(by: { $0.name.count > $1.name.count }) {
            let name = DataTable.folded(column.name)
            guard !name.isEmpty, folded.hasPrefix(name) else { continue }
            let rest = text.dropFirst(column.name.count)
            guard let next = rest.first, !next.isLetter, !next.isNumber else { continue }
            return (column, rest.trimmingCharacters(in: quotes))
        }
        return nil
    }

    /// "Food or Fun" and "Food, Fun", where no cell has just that in it but
    /// each of them is in one.
    private static func several(_ condition: DataQuery.Condition, in table: DataTable) -> [DataQuery.Condition]? {
        guard ![.above, .below, .from, .upTo].contains(condition.test) else { return nil }
        let kind = table.columns[condition.column].kind
        func isThere(_ value: String) -> Bool {
            var one = condition
            one.value = value
            one.test = condition.test == .is || condition.test == .isNot ? .is : .has
            return (kind == .text || table.isUsable(one)) && !table.matching(DataQuery(conditions: [one])).isEmpty
        }
        guard !isThere(condition.value) else { return nil }
        let ways = [#"\s+or\s+"#, #",\s+(?:or\s+)?|;\s*|\s+/\s+"#, #",\s+(?:or\s+)?|;\s*|\s+/\s+|\s+or\s+"#].map { way in
            condition.value.replacingOccurrences(of: way, with: "\n", options: [.regularExpression, .caseInsensitive])
                .components(separatedBy: "\n").map { $0.trimmingCharacters(in: quotes) }.filter { !$0.isEmpty }
        }.filter { parts in
            parts.count > 1 && (kind == .text || parts.allSatisfy { part in
                table.isUsable(DataQuery.Condition(column: condition.column, test: condition.test, value: part))
            })
        }
        // One of them may well be in no row: nothing was bought there.
        guard let parts = ways.first(where: { $0.allSatisfy(isThere) }) ?? ways.last(where: { $0.contains(where: isThere) }) else { return nil }
        return parts.map { DataQuery.Condition(column: condition.column, test: condition.test, value: $0) }
    }

    private static func places(of words: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while let place = text.range(of: words, options: .caseInsensitive, range: start..<text.endIndex) {
            found.append(place)
            start = place.upperBound
        }
        return found
    }

    private static func column(_ name: String, in columns: [DataTable.Column]) -> Int? {
        let asked = DataTable.folded(name).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        guard !asked.isEmpty else { return nil }
        return (columns.first { DataTable.folded($0.name) == asked }
            ?? columns.first { DataTable.folded($0.name).contains(asked) || asked.contains(DataTable.folded($0.name)) })?.id
    }
}
