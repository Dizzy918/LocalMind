//
//  TableQuestions.swift
//  LocalMind
//
//  "How much did I spend at Lidl in March?", asked of a spreadsheet. The
//  totals that come with a table are by column, month and category; this adds
//  up the rows that a question names, which a model did in its head, from as
//  many of the rows as reached it.
//

import Foundation

nonisolated enum TableQuestions {
    /// A table as `SpreadsheetText` wrote it, read back.
    struct Table {
        let name: String
        var header: [String]
        var rows: [[String]] = []
        /// The columns with totals of their own; nil in a text from before
        /// there were any.
        var counted: Set<String>?
        /// How many rows there were when the file was read. A file too long
        /// to attach whole ends somewhere in the middle.
        var expected: Int?
    }

    /// What the rows a question names add up to: "In Budget, 14 rows mention
    /// Lidl: Amount total 312.4, average 22.31". Empty for a question that
    /// names none, or all of them.
    static func results(for question: String, in texts: [String]) -> [String] {
        guard question.count <= 1_000 else { return [] }
        let terms = terms(of: question)
        let months = months(in: question)
        guard !terms.isEmpty || !months.isEmpty else { return [] }
        var found: [String] = []
        for text in texts where hasTables(text) {
            for table in tables(in: text) {
                found += results(for: question, terms: terms, months: months, in: table)
                if found.count >= 6 { return Array(found.prefix(6)) }
            }
        }
        return found
    }

    /// The documents with a table that has rows a question names. None for a
    /// long one: that's a word problem, with groceries of its own.
    static func documents(with question: String, in chunks: [KnowledgeChunk]) -> [UUID] {
        guard question.count <= 160 else { return [] }
        let withTables = Set(chunks.filter { hasTables($0.text) }.map(\.documentID))
        guard !withTables.isEmpty else { return [] }
        var order: [UUID] = []
        var passages: [UUID: [String]] = [:]
        for chunk in chunks where withTables.contains(chunk.documentID) {
            if passages[chunk.documentID] == nil { order.append(chunk.documentID) }
            passages[chunk.documentID, default: []].append(chunk.text)
        }
        return order.filter { !results(for: question, in: [KnowledgeBaseStore.stitch(passages[$0] ?? [])]).isEmpty }
    }

    /// Whether a question is after a number. A poem about a café isn't, even
    /// where a bank statement has one.
    static func asksForFigures(_ question: String) -> Bool {
        question.range(of: figureWords, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let figureWords = #"\b(?:how (?:much|many|often)|totals?|sum|average|mean|spen[dt]|spending|cost|paid|earn(?:ed)?|sold|"#
        + #"wie ?viele?|insgesamt|combien|total[ei]?|cu[aá]nt[oa]s?|quant[oaie]s?|hoeveel|ile|колко|общо|сколько|всего|скільки|"#
        + #"колико|koliko|kolik|πόσ[αοη]|συνολικά|mennyit?|összesen|hur mycket|hvor m[ey]get|hvor mye|kuinka paljon|ne kadar|toplam|c[âa]t|berapa)\b"#

    // MARK: - Tables

    static func hasTables(_ text: String) -> Bool { text.contains("## Table: ") || text.contains("## Sheet: ") }

    static func tables(in text: String) -> [Table] {
        var tables: [Table] = []
        var counted: Set<String>?
        var expected: Int?
        var isInRows = false
        var expectsHeader = false
        for line in text.split(separator: "\n") {
            if line.hasPrefix("## Totals of ") {
                counted = []
                expected = nil
                isInRows = false
            } else if line.hasPrefix("## Table: ") || line.hasPrefix("## Sheet: ") {
                let name = String(line.dropFirst(10))
                expectsHeader = true
                isInRows = true
                if name.hasSuffix(" (continued)"), !tables.isEmpty { continue }
                tables.append(Table(name: name, header: [], counted: counted, expected: expected))
                counted = nil
                expected = nil
            } else if line.hasSuffix("more characters not included]") || line == "… more rows not imported" {
                // Part of a table adds up to something else.
                if isInRows, !tables.isEmpty { tables.removeLast() }
                isInRows = false
            } else if !isInRows {
                if line.hasPrefix(ColumnFigures.opening) { expected = Int(line.dropFirst(ColumnFigures.opening.count).prefix { $0.isNumber }) }
                // "Amount: total 12, average 3"
                if let end = line.range(of: ": total ")?.lowerBound { counted?.insert(String(line[..<end])) }
            } else if let last = tables.indices.last {
                let cells = line.components(separatedBy: " | ")
                if expectsHeader {
                    expectsHeader = false
                    // The first block's, which every other repeats.
                    if tables[last].header.isEmpty { tables[last].header = cells }
                } else {
                    tables[last].rows.append(cells)
                }
            }
        }
        return tables
    }

    private static func results(for question: String, terms: [Term], months: [String], in table: Table) -> [String] {
        var header = table.header
        var rows = table.rows
        // A title above the columns' names was taken for them.
        while header.filter({ !$0.isEmpty }).count < 2, let next = rows.first {
            header = next
            rows.removeFirst()
        }
        rows = rows.filter { !ColumnFigures.isTotal($0) }
        guard rows.count >= ColumnFigures.fewestValues, table.expected == nil || table.expected == rows.count else { return [] }
        let columns = header.indices.map { column in rows.map { $0.indices.contains(column) ? $0[column] : "" } }
        var numbers: [Int: [Decimal?]] = [:]
        // The columns it names first: "the average fare", sixth in the table.
        let asked = Set(words(of: question))
        let order = header.indices.filter { !asked.isDisjoint(with: words(of: header[$0])) }
        for column in order + header.indices.filter({ !order.contains($0) }) where !header[column].isEmpty {
            // Whether 1,200 is a thousand was known when the file was read.
            if let counted = table.counted, !counted.contains(header[column]) { continue }
            guard !columns[column].contains(where: { $0.contains("%") }),
                  let values = ColumnFigures.values(in: columns[column], commaGroups: table.counted != nil),
                  !ColumnFigures.isLabel(header[column], values) else { continue }
            numbers[column] = values
            if numbers.count == 3 { break }
        }
        guard !numbers.isEmpty else { return [] }

        // The rows each word is in, in the columns of text.
        let texts = header.indices.filter { column in
            numbers[column] == nil && columns[column].contains { $0.contains(where: \.isLetter) }
        }
        let known = Set(header.flatMap { words(of: $0) })
        var groups: [(words: [String], rows: Set<Int>)] = []
        if !texts.isEmpty {
            let wanted = Set(terms.map(\.stem)).subtracting(known)
            var places: [String: Set<Int>] = [:]
            for row in rows.indices {
                for column in texts {
                    for word in words(of: columns[column][row]) where wanted.contains(word) { places[word, default: []].insert(row) }
                }
            }
            for term in terms {
                guard let place = places.removeValue(forKey: term.stem) else { continue }
                // "Whole Foods" is one shop.
                if let same = groups.firstIndex(where: { $0.rows == place }) {
                    groups[same].words.append(term.written)
                } else {
                    groups.append((words: [term.written], rows: place))
                }
            }
        }
        // A word in every row tells them from nothing. One in most does: left
        // out, a question about it got the figures of all the others too.
        groups = groups.filter { $0.rows.count < rows.count }

        let days = months.isEmpty ? nil : columns.lazy.compactMap { ColumnFigures.days(in: $0) }.first
        var inMonths: [(name: String, rows: Set<Int>)] = []
        if let days {
            for month in months {
                let place = Set(rows.indices.filter { row in
                    let day = days[row]
                    return month.count == 7 ? day.hasPrefix(month) : day.dropFirst(4).hasPrefix(month)
                })
                if !place.isEmpty { inMonths.append((monthName(month), place)) }
            }
        }

        func said(_ place: Set<Int>, _ what: String) -> String? {
            let figures = numbers.keys.sorted().compactMap { column -> String? in
                let values = place.compactMap { numbers[column]?[$0] }
                guard !values.isEmpty else { return nil }
                let total = values.reduce(Decimal(0), +)
                return "\(header[column]) total \(ColumnFigures.text(total))"
                    + (values.count == 1 ? "" : ", average \(ColumnFigures.text(ColumnFigures.rounded(total / Decimal(values.count), to: 2)))")
            }
            guard !figures.isEmpty else { return nil }
            return "In \(table.name), \(place.count) row\(place.count == 1 ? "" : "s") \(what): " + figures.joined(separator: "; ")
        }

        var lines: [String] = []
        for month in inMonths {
            var narrowed = false
            for group in groups {
                let both = group.rows.intersection(month.rows)
                guard !both.isEmpty else { continue }
                narrowed = true
                if let line = said(both, "in \(month.name) mention\(both.count == 1 ? "s" : "") “\(group.words.joined(separator: " "))”") { lines.append(line) }
            }
            if !narrowed, let line = said(month.rows, "in \(month.name)") { lines.append(line) }
        }
        if groups.count > 1 {
            let all = groups.dropFirst().reduce(groups[0].rows) { $0.intersection($1.rows) }
            if !all.isEmpty, let line = said(all, "mention\(all.count == 1 ? "s" : "") " + groups.map { "“\($0.words.joined(separator: " "))”" }.joined(separator: " and ") + (months.isEmpty ? "" : " in any month")) {
                lines.append(line)
            }
        }
        // Not to be taken for the month's.
        let always = months.isEmpty ? "" : " in any month"
        for group in groups {
            if let line = said(group.rows, "mention\(group.rows.count == 1 ? "s" : "") “\(group.words.joined(separator: " "))”\(always)") { lines.append(line) }
        }
        return Array(lines.prefix(4))
    }

    // MARK: - Words

    struct Term {
        /// As the question has it, for saying what was added up.
        let written: String
        let stem: String
    }

    /// The words of a question that may be in a row: not "how", "much" or
    /// "spend", which are in the names of films and people too.
    static func terms(of question: String) -> [Term] {
        var seen: Set<String> = []
        return question.split { !$0.isLetter && !$0.isNumber }.compactMap { word in
            guard let stem = words(of: String(word)).first, !common.contains(stem), seen.insert(stem).inserted else { return nil }
            return Term(written: String(word), stem: stem)
        }
    }

    /// Lowercase, without accents or a plural's s, three letters or more.
    private static func words(of text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 3 && $0.contains(where: \.isLetter) }
            .map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : String($0) }
    }

    private static let common: Set<String> = [
        "about", "add", "all", "and", "any", "are", "average", "been", "between", "bought", "buy", "can", "cost", "count", "did", "doe",
        "each", "entrie", "entry", "expense", "file", "find", "for", "from", "get", "give", "had", "has", "have", "highest", "how", "item",
        "its", "least", "list", "lowest", "made", "make", "many", "mean", "median", "month", "more", "most", "much", "not", "number", "our",
        "out", "over", "paid", "pay", "per", "please", "price", "row", "sale", "sheet", "show", "sold", "some", "spend", "spent", "spreadsheet", "sum",
        "table", "tell", "than", "that", "the", "their", "them", "there", "thi", "this", "time", "total", "wa", "was", "were", "what", "when", "where",
        "which", "who", "why", "will", "with", "year", "you", "your", "january", "february", "march", "april", "may", "june", "july",
        "august", "september", "october", "november", "december", "money", "altogether", "amount", "value", "day", "week", "only", "just",
    ]

    private static let monthNames = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
    ]

    /// "2026-03" for March 2026, "-03" for March of any year.
    private static func months(in question: String) -> [String] {
        var found: [String] = []
        for (index, name) in monthNames.enumerated() {
            // "may" is mostly a verb.
            let pattern = name == "May" ? #"\b(?:in|during|for|of|and) May\b(?: (\d{4}))?"# : "(?i)\\b\(name)\\b(?: (\\d{4}))?"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: question, range: NSRange(question.startIndex..., in: question)) {
                let year = Range(match.range(at: 1), in: question).map { String(question[$0]) } ?? ""
                let month = year + (index < 9 ? "-0" : "-") + String(index + 1)
                if !found.contains(month) { found.append(month) }
            }
        }
        // "Колко похарчих в Lidl през март?" was given the whole year's.
        // Not looked for in English, where Mars is a bar and Mart a shop.
        guard found.isEmpty else { return found }
        let words = question.split { !$0.isLetter && !$0.isNumber }.map { MonthNames.folded(String($0)) }
        guard english.isDisjoint(with: words) else { return [] }
        for (index, word) in words.enumerated() {
            guard let number = MonthNames.elsewhere[word] else { continue }
            // "marzo de 2026"
            let year = words.dropFirst(index + 1).prefix(2).first { $0.count == 4 && $0.allSatisfy(\.isNumber) } ?? ""
            let month = year + (number < 10 ? "-0" : "-") + String(number)
            if !found.contains(month) { found.append(month) }
        }
        return found
    }

    private static let english: Set<String> = ["how", "what", "the", "did", "much", "many", "which", "show", "my", "was", "were", "is", "all", "from"]

    private static func monthName(_ month: String) -> String {
        let number = Int(month.suffix(2)) ?? 1
        return monthNames[number - 1] + (month.count == 7 ? " \(month.prefix(4))" : "")
    }
}
