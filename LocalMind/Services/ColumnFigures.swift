//
//  ColumnFigures.swift
//  LocalMind
//
//  The totals of a table's number columns, worked out here and read by the
//  model with the table. "What did I spend in total?" was answered by a
//  language model adding up a hundred rows in its head, which it does with
//  great confidence and gets wrong; and a long table reaches it only in part.
//  A column that could be read two ways ("1.200" is a thousand or one and a
//  bit) gets none: no total is better than a wrong one.
//

import Foundation

nonisolated enum ColumnFigures {
    /// A column shorter than this is as easily read as described.
    static let fewestValues = 3
    /// How the figures begin, before the number of rows.
    static let opening = "Worked out exactly from all "
    private static let mostColumns = 8
    private static let mostGroups = 12
    private static let mostMonths = 24

    /// A few lines about the number columns of a table, for a model to
    /// answer from; empty when there is nothing to add up. `commaGroups` is
    /// false where a comma may well be the decimal mark: a file whose fields
    /// are separated by semicolons.
    static func lines(rows: [[String]], commaGroups: Bool = true) -> [String] {
        let rows = rows
            .map { $0.map(tidied) }
            .filter { $0.contains { !$0.isEmpty } }
        // A title above the table is a row of one cell.
        guard let top = rows.prefix(10).firstIndex(where: { row in row.filter { !$0.isEmpty }.count >= 2 }) else { return [] }
        let header = rows[top]
        // The columns' names, or the first row of a table without any.
        guard header.contains(where: { !$0.isEmpty && number($0, decimal: ".") == nil }),
              header.allSatisfy({ $0.isEmpty || number($0, decimal: ".") == nil || isYear($0) }) else { return [] }
        // A total that is already in the table would be counted twice.
        let body = withoutTotals(Array(rows.dropFirst(top + 1)))
        guard body.count >= fewestValues else { return [] }

        let columns = header.indices.map { column in body.map { $0.indices.contains(column) ? $0[column] : "" } }
        let numbers = columns.map { values(in: $0, commaGroups: commaGroups) }
        // What tells the rows apart: "highest 900 (Rent)" helps, "(Male)" doesn't.
        let name = header.indices.first { column in
            guard !header[column].isEmpty, numbers[column] == nil else { return false }
            let filled = columns[column].filter { !$0.isEmpty }
            return !filled.isEmpty && Set(filled).count * 5 >= filled.count * 4
        }

        let directions = directions(in: columns)
        let currencies = currencies(in: columns)
        var figures: [String] = []
        var added: [Int] = []
        for column in header.indices where !header[column].isEmpty && figures.count < mostColumns {
            guard let found = numbers[column], !isLabel(header[column], found) else { continue }
            let values = found.compactMap { $0 }
            guard let least = values.min(), let most = values.max() else { continue }
            let total = values.reduce(Decimal(0), +)
            // Percentages don't add up to anything.
            let isShare = columns[column].contains { $0.contains("%") }
            let places = min(4, max(2, values.map { max(0, -$0.exponent) }.max() ?? 0))
            if let currencies, !isShare, !isConverted(header[column], among: currencies) {
                figures.append("\(header[column]): total " + totals(of: found, by: currencies, kinds: directions) + ", not to be added together")
                continue
            }
            func said(_ value: Decimal) -> String { text(value) + (isShare ? "%" : "") }
            func place(_ value: Decimal) -> String {
                let at = found.indices.filter { found[$0] == value }
                guard let name, at.count == 1, !columns[name][at[0]].isEmpty else { return said(value) }
                return "\(said(value)) (\(columns[name][at[0]].prefix(40)))"
            }
            var parts = isShare ? [] : ["total \(said(total))\(sides(of: values, kinds: kinds(directions, found)).map { " (\($0))" } ?? "")"]
            parts.append("average \(said(rounded(total / Decimal(values.count), to: places)))")
            parts.append("lowest \(place(least))")
            parts.append("highest \(place(most))")
            if values.count < body.count { parts.append("\(values.count) values") }
            figures.append("\(header[column]): " + parts.joined(separator: ", "))
            if !isShare { added.append(column) }
        }
        guard !figures.isEmpty else { return [] }
        return ["\(opening)\(body.count) rows, so there is no need to add them up:"]
            + figures
            + (currencies == nil ? groups(header: header, columns: columns, numbers: numbers, directions: directions, adding: Array(added.prefix(2))) : [])
    }

    /// "EUR 312.4 (12 rows), USD 20 (1 row)"
    static func totals(of values: [Decimal?], by currencies: [String], kinds: [String]?) -> String {
        var found: [String: (values: [Decimal], kinds: [String])] = [:]
        for (index, value) in values.enumerated() {
            guard let value else { continue }
            found[currencies[index], default: ([], [])].values.append(value)
            found[currencies[index]]?.kinds.append(kinds?[index] ?? "")
        }
        let sorted = found.sorted { $0.value.values.count == $1.value.values.count ? $0.key < $1.key : $0.value.values.count > $1.value.values.count }
        return sorted.map { currency, those in
            let count = those.values.count
            let sides = sides(of: those.values, kinds: kinds == nil ? nil : those.kinds).map { ", \($0)" } ?? ""
            return "\(currency.isEmpty ? "without a currency" : currency) \(text(those.values.reduce(Decimal(0), +))) (\(count) row\(count == 1 ? "" : "s")\(sides))"
        }.joined(separator: ", ")
    }

    /// "Amount (EUR)" beside what was paid in others is all euros.
    static func isConverted(_ name: String, among currencies: [String]) -> Bool {
        let words = name.uppercased().split { !$0.isLetter && !"€$£".contains($0) }.map(String.init)
        return Set(currencies.map { $0.uppercased() }).contains { !$0.isEmpty && words.contains($0) }
    }

    /// The column that says which currency each amount is in, where that's
    /// more than one: euros and dollars in a column of plain numbers were
    /// added up as if they were the same.
    static func currencies(in columns: [[String]]) -> [String]? {
        columns.first { cells in
            var kinds: Set<String> = []
            for cell in cells where !cell.isEmpty {
                guard cell.count == 3 && codes.contains(cell.uppercased()) || ["€", "$", "£", "лв", "лв."].contains(cell) else { return false }
                kinds.insert(cell)
            }
            return kinds.count > 1
        }
    }

    private static let codes = Set("""
        EUR USD GBP BGN CHF JPY CNY CNH AUD CAD NZD SEK NOK DKK ISK PLN CZK HUF RON RSD HRK MKD ALL BAM MDL UAH RUB BYN GEL AMD AZN TRY ILS AED SAR QAR KWD BHD OMR JOD EGP MAD TND DZD ZAR NGN KES GHS \
        INR PKR BDT LKR NPR THB VND IDR MYR SGD PHP HKD TWD KRW KZT UZS MNT BRL ARS CLP COP PEN UYU PYG BOB MXN CRC GTQ DOP JMD TTD XAF XOF XPF XAU XAG DEM FRF ITL ESP ATS NLG BEF GRD BTC ETH LTC USDT USDC
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What came in and what went out, where a column has both: a month's
    /// total was the salary less the groceries, and was given as what was
    /// spent. nil where all are on one side of zero.
    /// `kinds` says for each where the table has it in words.
    static func sides(of values: [Decimal], kinds: [String]? = nil) -> String? {
        if let kinds {
            var sums: [String: Decimal] = [:]
            for (kind, value) in zip(kinds, values) { sums[kind, default: 0] += value }
            guard sums.count > 1 else { return nil }
            return sums.sorted { $0.key < $1.key }.map { "\($0.key.isEmpty ? "neither" : $0.key) \(text($0.value))" }.joined(separator: ", ")
        }
        let over = values.filter { $0 > 0 }
        let under = values.filter { $0 < 0 }
        guard !over.isEmpty, !under.isEmpty else { return nil }
        return "\(text(over.reduce(0, +))) above zero, \(text(under.reduce(0, +))) below"
    }

    /// The column that says which way the money went, where the amounts
    /// don't: "Debit" and "Credit", or a Dutch bank's "Af" and "Bij".
    static func directions(in columns: [[String]]) -> [String]? {
        columns.first { cells in
            let kinds = Set(cells.lazy.filter { !$0.isEmpty }.prefix(200).map { $0.lowercased() })
            guard kinds.count == 2, ways.contains(where: { !kinds.isDisjoint(with: $0.out) && !kinds.isDisjoint(with: $0.in) }) else { return false }
            return Set(cells.map { $0.lowercased() }).subtracting([""]).count == 2
        }
    }

    private static let ways: [(out: Set<String>, in: Set<String>)] = [
        (["debit", "dr", "d", "dbit", "db", "débit", "débito", "debito", "debet", "дебит", "дт"],
         ["credit", "cr", "c", "crdt", "crédit", "crédito", "credito", "кредит", "кт"]),
        (["af"], ["bij"]), (["kiadás", "terhelés"], ["bevétel", "jóváírás"]), (["soll", "s", "lastschrift", "belastung"], ["haben", "h", "gutschrift"]),
        (["expense", "expenses", "out", "outflow", "money out", "withdrawal", "payment", "sent"], ["income", "in", "inflow", "money in", "deposit", "received", "refund"]),
        (["разход", "изходящ", "расход", "списание", "видаток"], ["приход", "входящ", "доход", "зачисление", "пополнение", "надходження"]),
        (["dépense", "gasto", "cargo", "uscita", "spesa", "despesa", "saída", "uitgave", "obciążenie", "wydatek"],
         ["revenu", "ingreso", "abono", "entrata", "receita", "entrada", "inkomst", "uznanie", "przychód"]),
    ]

    /// The kinds of the rows that have a number.
    private static func kinds(_ directions: [String]?, _ found: [Decimal?]) -> [String]? {
        directions.map { zip($0, found).filter { $0.1 != nil }.map(\.0) }
    }

    /// Without line breaks and runs of spaces.
    private static func tidied(_ cell: String) -> String {
        guard cell.utf8.contains(where: { $0 <= 32 || $0 >= 128 }) else { return cell }
        return cell.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Totals by month, and by a column that sorts the rows into a few kinds:
    /// what was spent on food is asked about as often as what was spent.
    /// What was spent on average goes with it.
    private static func groups(header: [String], columns: [[String]], numbers: [[Decimal?]?], directions: [String]?, adding: [Int]) -> [String] {
        var lines: [String] = []
        var hasMonths = false
        for column in header.indices where !header[column].isEmpty && numbers[column] == nil && lines.count < 4 {
            let cells = columns[column]
            let filled = cells.filter { !$0.isEmpty }
            let days = days(in: cells)
            let isDates = days != nil
            if isDates && hasMonths { continue }
            let kinds = days?.map { String($0.prefix(7)) } ?? cells
            let distinct = Set(kinds.filter { !$0.isEmpty })
            guard distinct.count > 1, distinct.count <= (isDates ? mostMonths : mostGroups),
                  distinct.count * 2 <= filled.count, distinct.allSatisfy({ $0.count <= 40 }) else { continue }
            hasMonths = hasMonths || isDates
            for value in adding {
                guard let found = numbers[value] else { continue }
                var totals: [String: (values: [Decimal], ways: [String])] = [:]
                for (row, amount) in found.enumerated() {
                    guard let amount else { continue }
                    totals[kinds[row].isEmpty ? "none" : kinds[row], default: ([], [])].values.append(amount)
                    totals[kinds[row].isEmpty ? "none" : kinds[row]]?.ways.append(directions?[row] ?? "")
                }
                let sums = totals.mapValues { (sum: $0.values.reduce(Decimal(0), +), rows: $0.values.count, sides: sides(of: $0.values, kinds: directions == nil ? nil : $0.ways)) }
                let sorted = sums.sorted { isDates || $0.value.sum == $1.value.sum ? $0.key < $1.key : $0.value.sum > $1.value.sum }
                lines.append("Total \(header[value]) by \(isDates ? "month" : header[column]): " + sorted.map { kind, total in
                    let average = rounded(total.sum / Decimal(total.rows), to: 2)
                    return "\(kind) \(text(total.sum))" + (total.rows == 1 ? "" : " (\(total.rows) rows, average \(text(average))\(total.sides.map { ", " + $0 } ?? ""))")
                }.joined(separator: ", "))
            }
        }
        return lines
    }

    // MARK: - Reading numbers

    /// A column's numbers, nil where a cell is empty; nil altogether when
    /// something in it isn't a number, or could be either of two.
    static func values(in cells: [String], commaGroups: Bool) -> [Decimal?]? {
        let filled = cells.filter { !isBlank($0) }
        guard filled.count >= fewestValues, let decimal = decimalMark(of: filled, commaGroups: commaGroups) else { return nil }
        // 007 and 02134 are names made of digits.
        guard !filled.contains(where: { $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber) }) else { return nil }
        var result: [Decimal?] = []
        var units: Set<String> = []
        for cell in cells {
            if isBlank(cell) { result.append(nil); continue }
            guard let value = number(cell, decimal: decimal) else { return nil }
            units.insert(cell.filter { $0.isLetter || $0.isCurrencySymbol || $0 == "%" }.lowercased().replacingOccurrences(of: "e", with: ""))
            result.append(value)
        }
        // Euros and dollars don't add up, whatever the sum says.
        return units.subtracting([""]).count > 1 ? nil : result
    }

    /// "." or "," as a column's decimal mark; nil when it can't be told.
    static func decimalMark(of cells: [String], commaGroups: Bool) -> Character? {
        var says: Set<Character> = []
        var unsure: Set<Character> = []
        for cell in cells where cell.utf8.contains(where: { $0 == 46 || $0 == 44 }) {
            // Up to the last digit: the point in "12 лв." is no mark.
            let cell = cell[..<(cell.lastIndex { $0.isNumber }.map(cell.index(after:)) ?? cell.startIndex)]
            let marks = cell.filter { $0 == "." || $0 == "," }
            guard let last = marks.last else { continue }
            let other: Character = last == "." ? "," : "."
            if Set(marks).count == 2 {
                says.insert(last)
            } else if marks.count > 1 {
                says.insert(other)
            } else if let place = cell.firstIndex(of: last) {
                let after = cell[cell.index(after: place)...].prefix { $0.isNumber }.count
                let before = cell[..<place].filter(\.isNumber)
                if after != 3 || before.isEmpty || before.first == "0" || before.count > 3 {
                    says.insert(last)
                } else {
                    unsure.insert(last)
                }
            }
        }
        if says.count > 1 { return nil }
        if let told = says.first { return told }
        if unsure.isEmpty { return "." }
        return unsure == [","] && commaGroups ? "." : nil
    }

    /// "1,234.50", "€ 12", "(40)", "-3.5%" or "12 лв." as a number.
    static func number(_ cell: String, decimal: Character) -> Decimal? {
        // Most cells are plain, and a long export has half a million.
        var points = 0
        let isPlain = cell.utf8.allSatisfy { byte in
            if byte == 46 { points += 1 }
            return (48...57).contains(byte) || byte == 46
        }
        if isPlain, points == 0 || (points == 1 && decimal == "."), cell.utf8.first != 46, cell.utf8.last != 46, !cell.isEmpty {
            return Decimal(string: cell, locale: Locale(identifier: "en_US_POSIX"))
        }
        guard cell.contains(where: \.isNumber) else { return nil }
        var text = cell.replacingOccurrences(of: "\u{2212}", with: "-")
        var isNegative = false
        if text.hasPrefix("("), text.hasSuffix(")") {
            isNegative = true
            text = String(text.dropFirst().dropLast())
        }
        let plain = NSRange(text.startIndex..., in: text)
        guard let match = shape?.firstMatch(in: text, range: plain),
              let digits = Range(match.range(at: 2), in: text) else { return nil }
        let signs = text[..<digits.lowerBound] + text[digits.upperBound...]
        // "INV 1023" is no amount.
        let letters = signs.filter { $0.isASCII && $0.isUppercase }
        guard letters.count < 3 || codes.contains(letters) else { return nil }
        if signs.contains("-") { isNegative.toggle() }
        let group: Character = decimal == "." ? "," : "."
        var body = String(text[digits]).filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
        // Groups are of two or three digits, as in 1,234,567 and 12,34,567.
        let parts = body.split(separator: decimal, omittingEmptySubsequences: false)
        guard parts.count <= 2, !(parts.last?.contains(group) == true && parts.count == 2) else { return nil }
        if parts[0].contains(group) {
            let groups = parts[0].split(separator: group, omittingEmptySubsequences: false)
            guard groups.last?.count == 3, groups.dropFirst().allSatisfy({ (2...3).contains($0.count) }),
                  (1...3).contains(groups[0].count) else { return nil }
        }
        body.removeAll { $0 == group }
        if decimal == "," { body = body.replacingOccurrences(of: ",", with: ".") }
        guard let value = Decimal(string: body, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return isNegative ? -value : value
    }

    /// A sign and a currency on either side of the digits, and nothing else:
    /// "12 kg" is left alone, since the next row may be in grams.
    private static let shape = try? NSRegularExpression(pattern:
        #"^([-+]?\s?(?:\p{Sc}|[A-Z]{1,3}\p{Sc}|[A-Z]{3})?\s?[-+]?)((?:\d[\d.,'’\s]*|[.,]\d+)(?:[eE][-+]?\d+)?)(\s?-?(?:\p{Sc}|[A-Z]{3}|лв\.?|kr\.?|zł|Kč|Ft|lei|%)?-?)$"#)

    private static func isBlank(_ cell: String) -> Bool {
        ["", "-", "–", "—", "n/a", "na", "null", "none", "?"].contains(cell.lowercased())
    }

    // MARK: - What not to add up

    /// A row whose name is Total, Subtotal, or the same in another language.
    static func isTotal(_ row: [String]) -> Bool {
        guard let first = row.first(where: { !$0.isEmpty }) else { return false }
        let words = first.lowercased().split { !$0.isLetter }.map(String.init)
        guard let start = words.first, let end = words.last else { return false }
        if totals.contains(start) || totals.contains(end) { return true }
        // The average under a column isn't one more of its numbers.
        if words.count <= 2, averages.contains(start) { return true }
        // "Balance at start of period" and nothing else but its amount,
        // in the column of the money that came in.
        return row.count >= 4 && row.lazy.filter { !isBlank($0) }.count <= 2 && words.contains(where: balances.contains)
    }

    /// The rows of a table that are its own, without those that add up others.
    static func withoutTotals(_ rows: [[String]]) -> [[String]] {
        var rows = rows.filter { !isTotal($0) }
        // A sum at the bottom that nobody gave a name counted everything twice.
        guard rows.count > fewestValues, let last = rows.last else { return rows }
        let places = last.indices.filter { !isBlank(last[$0]) }
        guard !places.isEmpty, places.count < rows[rows.count - 2].filter({ !isBlank($0) }).count,
              places.allSatisfy({ last[$0].contains(where: \.isNumber) }) else { return rows }
        let isSum = places.contains { place in
            guard let found = values(in: rows.map { $0.indices.contains(place) ? $0[place] : "" }, commaGroups: true), let sum = found.last ?? nil else { return false }
            let above = found.dropLast().compactMap { $0 }
            return above.count > 1 && sum != 0 && abs(above.reduce(Decimal(0), +) - sum) < Decimal(sign: .plus, exponent: -2, significand: 1)
        }
        if isSum { rows.removeLast() }
        return rows
    }

    private static let averages: Set<String> = ["average", "averages", "avg", "mean", "median", "durchschnitt", "mittelwert", "moyenne", "promedio", "gemiddelde", "średnia", "средно", "среднее"]

    private static let balances: Set<String> = [
        "balance", "saldo", "solde", "kontostand", "sald", "zůstatek", "zostatok", "egyenleg", "bakiye", "салдо", "баланс", "остаток", "υπόλοιπο", "残高", "余额",
    ]

    private static let totals: Set<String> = [
        "total", "totals", "subtotal", "sum", "totale", "totaal", "gesamt", "gesamtsumme", "summe", "zwischensumme",
        "suma", "razem", "celkem", "итого", "всего", "общо", "всичко", "сума", "toplam", "summa", "totalt", "yhteensä",
        "合計", "合计", "总计", "小計", "小计", "합계",
    ]

    /// Numbers that name something: an ID, a year, a postcode, a running
    /// count. Adding them up says nothing.
    static func isLabel(_ name: String, _ found: [Decimal?]) -> Bool {
        let words = name.lowercased().split { !$0.isLetter && $0 != "#" }.map(String.init)
        if words.contains(where: labels.contains) || name.hasSuffix("ID") || name.hasSuffix("Id") { return true }
        let values = found.compactMap { $0 }
        if values.allSatisfy({ $0 >= 1900 && $0 <= 2100 && $0.exponent >= 0 }) { return true }
        // The number of an account or a payment.
        if values.count > 1, values.allSatisfy({ abs($0) >= 100_000_000 && $0.exponent >= 0 }) { return true }
        // 20260314, as some banks have it.
        if values.allSatisfy({ $0 >= 19_000_101 && $0 <= 21_001_231 && $0.exponent >= 0 && day(of: text($0)) != nil }) { return true }
        return zip(values, values.dropFirst()).allSatisfy { $1 - $0 == 1 }
    }

    private static let labels: Set<String> = [
        "id", "ids", "no", "nr", "#", "number", "year", "month", "day", "zip", "postcode", "postal", "phone", "mobile", "tel", "code",
        "symbol", "reference", "referenz", "referentie", "transactiereferentie", "rate", "kurs", "wechselkurs", "umrechnungskurs", "koers", "kurz", "číslo", "numer", "volgnr", "kontonummer", "blz",
        "balance", "saldo", "index", "row", "rank", "latitude", "longitude", "lat", "lon", "lng", "isbn", "ean", "sku", "account", "iban",
        "наличност", "салдо", "баланс", "остатък", "остаток", "solde", "kontostand", "balans", "bakiye", "година", "код", "номер", "телефон", "jahr", "plz", "telefon", "año", "année",
    ]

    private static func isYear(_ text: String) -> Bool {
        text.count == 4 && (text.hasPrefix("19") || text.hasPrefix("20")) && text.allSatisfy(\.isNumber)
    }

    /// "2026-03-14", with or without a time, as spreadsheets' dates come out.
    static func isDay(_ text: String) -> Bool {
        text.range(of: #"^\d{4}-(0[1-9]|1[0-2])-\d{2}($|[ T])"#, options: .regularExpression) != nil
    }

    /// Whether it's a day, however it's written.
    static func isDate(_ text: String) -> Bool { day(of: text) != nil }

    /// A column of dates as "2026-03-14", empty where a cell is; nil when
    /// something else is in it, or when 03/04/2026 could be either month.
    /// Only spreadsheets' own dates used to count, and hardly a bank writes
    /// them so: "in March" was given what was spent all year.
    static func days(in cells: [String]) -> [String]? {
        var days: [(cell: Int, year: Int, first: Int, second: Int)] = []
        var result = Array(repeating: "", count: cells.count)
        var isDayFirst: Bool?
        var hasAny = false
        for (index, cell) in cells.enumerated() where !isBlank(cell) {
            hasAny = true
            switch day(of: cell) {
            case .told(let year, let month, let day):
                result[index] = String(format: "%04d-%02d-%02d", year, month, day)
            case .either(let year, let first, let second, let isDotted):
                guard first <= 12 || second <= 12 else { return nil }
                if first > 12 || second > 12 || isDotted {
                    let says = isDotted || first > 12
                    guard isDayFirst == nil || isDayFirst == says, !says || second <= 12 else { return nil }
                    isDayFirst = says
                }
                days.append((index, year, first, second))
            case nil: return nil
            }
        }
        guard hasAny else { return nil }
        guard !days.isEmpty else { return result }
        guard let isDayFirst else { return nil }
        for (cell, year, first, second) in days {
            result[cell] = String(format: "%04d-%02d-%02d", year, isDayFirst ? second : first, isDayFirst ? first : second)
        }
        return result
    }

    private enum Day {
        case told(year: Int, month: Int, day: Int)
        case either(year: Int, first: Int, second: Int, isDotted: Bool)
    }

    /// "2026-03-14 10:00", "14.03.2026 г.", "3/14/26", "14 Mar 2026",
    /// "March 14, 2026" or "20260314".
    private static func day(of cell: String) -> Day? {
        guard cell.count <= 40, cell.first?.isNumber == true || cell.first?.isLetter == true, cell.contains(where: \.isNumber) else { return nil }
        func told(_ year: Int, _ month: Int, _ day: Int) -> Day? {
            (1900...2100).contains(year) && (1...12).contains(month) && (1...31).contains(day) ? .told(year: year, month: month, day: day) : nil
        }
        if isDay(cell) {
            let parts = cell.prefix(10).split(separator: "-").compactMap { Int($0) }
            return parts.count == 3 ? told(parts[0], parts[1], parts[2]) : nil
        }
        let words = cell.split { !$0.isLetter && !$0.isNumber }
        if words.count == 1, cell.count == 8, let number = Int(cell) { return told(number / 10_000, number / 100 % 100, number % 100) }
        guard words.count >= 3, words.dropFirst(3).allSatisfy({ $0.count <= 3 }) else { return nil }
        let numbers = words.prefix(3).map { Int($0) }
        switch (numbers[0], numbers[1], numbers[2]) {
        case (let year?, let month?, let day?) where words[0].count == 4: return told(year, month, day)
        case (let first?, let second?, let year?):
            let isDotted = cell.contains(".") && !cell.contains("/")
            // "1.4.22" is a version as easily as a day.
            guard words[2].count == 4 || (words[2].count == 2 && (cell.contains("/") || words[0].count + words[1].count == 4)),
                  (1...31).contains(first), (1...31).contains(second) else { return nil }
            let full = words[2].count == 4 ? year : 2000 + year
            guard (1900...2100).contains(full) else { return nil }
            return .either(year: full, first: first, second: second, isDotted: isDotted)
        case (let day?, nil, let year?): return month(words[1]).flatMap { told(words[2].count == 2 ? 2000 + year : year, $0, day) }
        case (nil, let day?, let year?): return month(words[0]).flatMap { told(year, $0, day) }
        default: return nil
        }
    }

    static func month(_ word: Substring) -> Int? {
        let word = MonthNames.folded(String(word))
        return english.firstIndex { $0 == word || $0.prefix(3) == word || (word == "sept" && $0 == "september") }.map { $0 + 1 } ?? MonthNames.elsewhere[word]
    }

    private static let english = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    // MARK: - Writing numbers

    static func rounded(_ value: Decimal, to places: Int) -> Decimal {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, places, .plain)
        return result
    }

    static func text(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: rounded(value, to: 6)).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }
}

private extension Character {
    nonisolated var isCurrencySymbol: Bool {
        unicodeScalars.first?.properties.generalCategory == .currencySymbol
    }
}
