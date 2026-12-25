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
    /// names none, or all of them. `earlier` are the questions before it,
    /// for "And in April?"
    static func results(for question: String, after earlier: [String] = [], in texts: [String], today: Date = Date()) -> [String] {
        guard question.count <= 1_000 else { return [] }
        let asked = asked(question, after: earlier.suffix(4), today: today)
        guard asked.terms.contains(where: { !$0.isEmpty }) || !asked.time.isEmpty else { return [] }
        var found: [String] = []
        for text in texts where hasTables(text) {
            for table in tables(in: text) {
                found += results(for: asked, in: table, today: today)
                if found.count >= 6 { return Array(found.prefix(6)) }
            }
        }
        return found
    }

    private struct Asked {
        /// The words that may name rows, and after them those of the
        /// questions it follows, for when its own name none.
        var terms: [[Term]]
        var time: AskedTime
        /// The columns it may name.
        var words: Set<String>
        var isForMost: Bool
        /// What it gives a capital letter, a shop or a person as like as not.
        var names: [Term] = []
        /// Those after "without", which name the rows to leave out.
        var excluded: Set<String> = []
        var hasToNameRows = false
    }

    /// "How much did I spend at Lidl in March?" "And in April?" was given
    /// April's total for every shop. A few words that don't say what they
    /// ask for are about what the question before them was.
    private static func asked(_ question: String, after earlier: ArraySlice<String>, today: Date) -> Asked {
        var asked = Asked(
            terms: [terms(of: question)], time: AskedTime(in: question, today: today), words: Set(words(of: question)),
            isForMost: question.range(of: mostWords, options: [.regularExpression, .caseInsensitive]) != nil
        )
        // The month in "for food in November" isn't a name: it was in "Salary
        // November" too, and that came along with what the food was.
        if !asked.time.isEmpty { asked.terms[0].removeAll { AskedTime.isTime($0.written) } }
        asked.names = names(in: question)
        if let without = question.range(of: withoutWords, options: [.regularExpression, .caseInsensitive]) {
            asked.excluded = Set(terms(of: String(question[without.upperBound...])).map(\.stem))
        }
        guard let previous = earlier.last, previous.count <= 1_000, !asksForFigures(question),
              question.split(whereSeparator: \.isWhitespace).count <= 7 else { return asked }
        let before = self.asked(previous, after: earlier.dropLast(), today: today)
        guard asksForFigures(previous) || before.terms.count > 1 else { return asked }
        if asked.time.isEmpty, !asked.time.isUnclear {
            // "And at Billa?" names rows of its own, "Thanks!" doesn't.
            asked.time = before.time
            asked.hasToNameRows = true
        }
        asked.excluded.formUnion(before.excluded.subtracting(asked.terms[0].map(\.stem)))
        asked.terms += before.terms
        asked.words.formUnion(before.words)
        asked.isForMost = before.isForMost
        return asked
    }

    /// The words of a question that are names of something, as like as not.
    /// Every noun has a capital in German, where a shop follows "bei".
    private static func names(in question: String) -> [Term] {
        let words = question.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let isGerman = !Set(words.map { $0.lowercased() }).isDisjoint(with: ["wie", "habe", "ich", "bei", "war", "haben", "wir", "welche", "im", "für"])
        let capital = Set(words.enumerated().filter { index, word in
            index > 0 && word.first?.isUppercase == true && !AskedTime.isTime(word) && (!isGerman || words[index - 1].lowercased() == "bei")
        }.map(\.element))
        return terms(of: question).filter { capital.contains($0.written) }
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
        question.range(of: figureWords + "|" + mostWords, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let figureWords = #"\b(?:how (?:much|many|often)|totals?|sum|average|mean|spen[dt]|spending|cost|paid|earn(?:ed)?|sold|"#
        + #"wie ?viele?|insgesamt|combien|total[ei]?|cu[aá]nt[oa]s?|quant[oaie]s?|hoeveel|ile|колко|общо|сколько|всего|скільки|"#
        + #"колико|koliko|kolik|πόσ[αοη]|συνολικά|mennyit?|összesen|hur mycket|hvor m[ey]get|hvor mye|kuinka paljon|ne kadar|toplam|c[âa]t|berapa)\b"#

    private static let withoutWords = #"\b(?:without|except|excluding|excepting|(?:apart|aside) from|other than|besides|not (?:counting|including|at|on|for)|outside(?: of)?|ohne|außer|ausser|abgesehen von|sans|sauf|hormis|"#
        + #"sin|excepto|salvo|senza|tranne|sem|exceto|zonder|behalve|bez|oprócz|без|освен|кроме|окрім)\b"#

    /// "What was my biggest expense last month?" is after a row.
    private static let mostWords = #"\b(?:biggest|largest|highest|most expensive|smallest|lowest|cheapest|най-?\s?(?:гол[ея]м|висок|скъп|мал[ъ]?к|ниск|нисък|евтин)\p{L}*|"#
        + #"größte[rsn]?|höchste[rsn]?|teuerste[rsn]?|kleinste[rsn]?|billigste[rsn]?|plus (?:grande?|grosse?|gros|chère|cher|élevée?|petite?)|más (?:grande|car[oa]|alt[oa]|barat[oa])|"#
        + #"mayor|più (?:grande|car[oa]|alt[oa])|maior|mais car[oa]|grootste|duurste|największ\p{L}*|najdroższ\p{L}*|сам\p{L}+ (?:больш|дорог|крупн|высок|дешев|маленьк)\p{L}*|найбільш\p{L}*|найдорожч\p{L}*)\b"#

    // MARK: - Tables

    static func hasTables(_ text: String) -> Bool { hasWrittenTables(text) || StatementLines.mayBeIn(text) }

    private static func hasWrittenTables(_ text: String) -> Bool { text.contains("## Table: ") || text.contains("## Sheet: ") }

    static func tables(in text: String) -> [Table] {
        if !hasWrittenTables(text) {
            return StatementLines.table(in: text).map { [Table(name: "the statement", header: $0.header, rows: $0.rows)] } ?? []
        }
        var tables: [Table] = []
        var counted: Set<String>?
        var expected: Int?
        var isInRows = false
        var expectsHeader = false
        var isAfterGap = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                isAfterGap = true
                continue
            }
            defer { isAfterGap = false }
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
            } else if isAfterGap {
                // What a letter says after its table, or the next file of
                // several, was taken for more rows of it.
                isInRows = false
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

    private static func results(for asked: Asked, in table: Table, today: Date) -> [String] {
        var header = table.header
        var rows = table.rows
        // A title above the columns' names was taken for them.
        while header.filter({ !$0.isEmpty }).count < 2, let next = rows.first {
            header = next
            rows.removeFirst()
        }
        rows = ColumnFigures.withoutTotals(rows)
        guard rows.count >= ColumnFigures.fewestValues, table.expected == nil || table.expected == rows.count else { return [] }
        let columns = header.indices.map { column in rows.map { $0.indices.contains(column) ? $0[column] : "" } }
        var numbers: [Int: [Decimal?]] = [:]
        // The columns it names first: "the average fare", sixth in the table.
        let order = header.indices.filter { !asked.words.isDisjoint(with: words(of: header[$0])) }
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
        var leftOut: (words: [String], rows: Set<Int>) = ([], [])
        if !texts.isEmpty {
            // "Лидл" is LIDL on the statement.
            var latin: [String: String] = [:]
            for term in asked.terms.joined() where isCyrillic(term.stem) { latin[inLatin(term.stem)] = term.stem }
            let wanted = Set(asked.terms.joined().map(\.stem)).subtracting(known)
            var places: [String: Set<Int>] = [:]
            for row in rows.indices {
                for column in texts {
                    for word in words(of: columns[column][row]) {
                        if wanted.contains(word) {
                            places[word, default: []].insert(row)
                        } else if !latin.isEmpty, let written = latin[inLatin(word)], wanted.contains(written) {
                            places[written, default: []].insert(row)
                        }
                    }
                }
            }
            let naming = asked.terms.prefix(asked.hasToNameRows ? 1 : asked.terms.count).first { $0.contains { places[$0.stem].map { $0.count < rows.count } ?? false } } ?? []
            for term in naming {
                guard let place = places.removeValue(forKey: term.stem) else { continue }
                if asked.excluded.contains(term.stem) {
                    leftOut.words.append(term.written)
                    leftOut.rows.formUnion(place)
                    continue
                }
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
        guard !asked.hasToNameRows || !groups.isEmpty else { return [] }

        let missing = asked.names.filter { name in
            guard !known.contains(name.stem) else { return false }
            return groups.isEmpty && !texts.contains { column in columns[column].contains { words(of: $0).contains(name.stem) } }
        }.map { "“\($0.written)”" }.joined(separator: " or ")

        let days = asked.time.isEmpty ? nil : columns.lazy.compactMap { ColumnFigures.days(in: $0) }.first
        var inPeriods: [(name: String, rows: Set<Int>)] = []
        if let days {
            for period in asked.time.periods(for: days, today: today) {
                inPeriods.append((period.name, Set(rows.indices.filter { period.contains(days[$0]) })))
            }
        }

        // Not to be taken for the month's, or for last summer's.
        let always = asked.time.isEmpty && !asked.time.isUnclear ? "" : " at any time"
        let directions = ColumnFigures.directions(in: columns)
        let currencies = ColumnFigures.currencies(in: columns)
        func said(_ place: Set<Int>, _ what: String) -> String? {
            let figures = numbers.keys.sorted().compactMap { column -> String? in
                let values = place.compactMap { numbers[column]?[$0] }
                guard !values.isEmpty else { return nil }
                if let currencies, !ColumnFigures.isConverted(header[column], among: currencies) {
                    let rows = place.sorted()
                    return "\(header[column]) total \(ColumnFigures.totals(of: rows.map { numbers[column]?[$0] ?? nil }, by: rows.map { currencies[$0] }, kinds: directions.map { ways in rows.map { ways[$0] } }))"
                }
                let total = values.reduce(Decimal(0), +)
                var ends = ""
                if asked.isForMost, values.count > 1, let least = values.min(), let most = values.max(), least != most {
                    // Which of them is the biggest expense depends on whether
                    // the table has it as 60 or as -60, so both ends go along.
                    func end(_ value: Decimal) -> String {
                        let at = place.filter { numbers[column]?[$0] == value }.sorted()
                        let row = at.first.map { rows[$0].enumerated().filter { $0.offset != column && !$0.element.isEmpty }.map(\.element).joined(separator: ", ") } ?? ""
                        return "\(ColumnFigures.text(value))" + (row.isEmpty ? "" : " (\(row.prefix(100))\(at.count > 1 ? ", and \(at.count - 1) more" : ""))")
                    }
                    ends = ", highest \(end(most)), lowest \(end(least))"
                }
                return "\(header[column]) total \(ColumnFigures.text(total))"
                    + (ColumnFigures.sides(of: values, kinds: directions.map { ways in place.filter { numbers[column]?[$0] != nil }.map { ways[$0] } }).map { " (\($0))" } ?? "")
                    + (values.count == 1 ? "" : ", average \(ColumnFigures.text(ColumnFigures.rounded(total / Decimal(values.count), to: 2)))")
                    + ends
            }
            guard !figures.isEmpty else { return nil }
            return "In \(table.name), \(place.count) row\(place.count == 1 ? "" : "s") \(what): " + figures.joined(separator: "; ")
        }

        var lines: [String] = []
        // "How much did I spend without the rent?" got what the rent was.
        if !leftOut.rows.isEmpty {
            let kept = groups.reduce(Set(rows.indices).subtracting(leftOut.rows)) { $0.intersection($1.rows) }
            let naming = groups.map { "“\($0.words.joined(separator: " "))”" }.joined(separator: " and ")
            let what = (naming.isEmpty ? "" : "with \(naming) ") + "without " + leftOut.words.map { "“\($0)”" }.joined(separator: " or ")
            lines += inPeriods.compactMap { said(kept.intersection($0.rows), "\($0.name) \(what)") }
            if inPeriods.isEmpty, let line = said(kept, what + always) { lines.append(line) }
            return Array(lines.prefix(4))
        }
        for period in inPeriods {
            var narrowed = false
            for group in groups {
                let both = group.rows.intersection(period.rows)
                let words = "“\(group.words.joined(separator: " "))”"
                if both.isEmpty {
                    // Or the rest of the month was taken for the answer.
                    lines.append("In \(table.name), no rows \(period.name) mention \(words)")
                } else if let line = said(both, "\(period.name) mention\(both.count == 1 ? "s" : "") \(words)") {
                    narrowed = true
                    lines.append(line)
                }
            }
            // What was spent in March isn't what was spent at a shop that's
            // nowhere in it.
            if !narrowed, let line = said(period.rows, period.name + (missing.isEmpty ? "" : (period.rows.count == 1 ? ", which doesn't mention " : ", none of which mentions ") + missing)) { lines.append(line) }
        }
        if groups.count > 1 {
            let all = groups.dropFirst().reduce(groups[0].rows) { $0.intersection($1.rows) }
            if !all.isEmpty, let line = said(all, "mention\(all.count == 1 ? "s" : "") " + groups.map { "“\($0.words.joined(separator: " "))”" }.joined(separator: " and ") + always) {
                lines.append(line)
            }
        }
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
            .map { withoutPlural(String($0)) }
    }

    private static func withoutPlural(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
    }

    private static func isCyrillic(_ word: String) -> Bool { word.unicodeScalars.contains { (0x400..<0x530).contains($0.value) } }

    /// A folded word in Latin letters, to compare names by: "Илия" and
    /// "Iliya", "Николай" and "Nikolay" or "Nikolai".
    static func inLatin(_ word: String) -> String {
        guard isCyrillic(word) else { return word.replacingOccurrences(of: "y", with: "i") }
        // "Boris" has lost its s by now, "Борис" hasn't.
        return withoutPlural(word.map { letters[$0] ?? String($0) }.joined()).replacingOccurrences(of: "y", with: "i")
    }

    private static let letters: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i", "й": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o",
        "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sht", "ъ": "a", "ь": "", "ю": "yu", "я": "ya",
        "ы": "i", "э": "e", "і": "i",
    ]

    private static let common: Set<String> = [
        "without", "except", "excluding", "apart", "aside", "besides", "counting", "including", "outside", "everything", "other", "else",
        "about", "add", "all", "and", "any", "are", "average", "been", "between", "bought", "buy", "can", "cost", "count", "did", "doe",
        "each", "entrie", "entry", "expense", "file", "find", "for", "from", "get", "give", "had", "has", "have", "highest", "how", "item",
        "its", "least", "list", "lowest", "made", "make", "many", "mean", "median", "month", "more", "most", "much", "not", "number", "our",
        "out", "over", "paid", "pay", "per", "please", "price", "row", "sale", "sheet", "show", "sold", "some", "spend", "spent", "spreadsheet", "sum",
        "table", "tell", "than", "that", "the", "their", "them", "there", "thi", "this", "time", "total", "wa", "was", "were", "what", "when", "where",
        "which", "who", "why", "will", "with", "year", "you", "your", "last", "past", "previou", "biggest", "largest", "smallest", "cheapest", "expensive", "yesterday", "today", "quarter", "january", "february", "march", "april", "may", "june", "july",
        "august", "september", "october", "november", "december", "money", "altogether", "amount", "value", "day", "week", "only", "just",
    ]
}
