//
//  StatementLines.swift
//  LocalMind
//
//  A bank statement in a PDF is lines of text: a day, what it was, an amount
//  and what's left. "How much did I spend at Lidl?" had a model pick those
//  lines out and add them up in its head. They are read as a table here, but
//  only when it's certain what each number is: when every balance follows
//  from the one before it and the amount, or each amount has its sign.
//

import Foundation

nonisolated enum StatementLines {
    /// Whether some lines end in an amount. Quick, for going through all the
    /// passages of a library.
    static func mayBeIn(_ text: String) -> Bool {
        var found = 0
        // The last bytes of the line so far, "." and "," as 1, digits as 2.
        var tail: [UInt8] = [0, 0, 0]
        var lineHasAmount = false
        var sinceAmount = 0
        func ends() -> Bool { lineHasAmount && sinceAmount <= 6 }
        for byte in text.utf8 {
            if byte == 10 {
                if ends() {
                    found += 1
                    if found == 3 { return true }
                }
                lineHasAmount = false
                tail = [0, 0, 0]
                continue
            }
            sinceAmount += 1
            tail[0] = tail[1]
            tail[1] = tail[2]
            tail[2] = (48...57).contains(byte) ? 2 : byte == 44 || byte == 46 ? 1 : 0
            if tail[0] == 1, tail[1] == 2, tail[2] == 2 {
                lineHasAmount = true
                sinceAmount = 0
            }
        }
        return ends() && found == 2
    }

    /// The columns and rows of a statement; nil in anything else, and where
    /// the numbers don't prove what they are.
    static func table(in text: String) -> (header: [String], rows: [[String]])? {
        // Part of a statement adds up to something else.
        guard mayBeIn(text), !text.contains("more characters not included]") else { return nil }
        for spaced in [false, true] {
            let lines = entries(in: text, spaced: spaced)
            guard lines.entries.count >= 3 else { continue }
            if let found = byBalance(lines.entries, others: lines.others) ?? bySign(lines.entries, unspaced: spaced) {
                let days = days(of: lines.entries.map(\.day), in: text)
                let rows = zip(lines.entries, found.values).enumerated().map { index, row in [days[index], row.0.about.split(separator: " ").joined(separator: " ")] + row.1 }
                return (["Date", "Description"] + found.names, rows)
            }
        }
        return nil
    }

    // MARK: - Lines

    private struct Amount: Equatable {
        /// Without its sign.
        let value: Decimal
        /// -1 or 1 where it's printed, 0 where not.
        let sign: Int
        /// Whether that was by letters for debit and credit.
        let isMarked: Bool
        var signed: Decimal { sign < 0 ? -value : value }
    }

    private struct Entry {
        let day: String
        var about: String
        /// From the end of the line backwards.
        let amounts: [Amount]
    }

    private static let months = #"\p{L}{3,10}\.?"#
    private static let day = try? NSRegularExpression(pattern:
        #"^\s*((?:\d{4}-\d{2}-\d{2}|\d{1,2}[./-]\d{1,2}(?:[./-](?:\d{4}|\d{2}))?\.?(?=\s)|\d{1,2}[ -]"# + months
        + #"(?:[ -]\d{4}\b)?|[A-Z][a-z]{2,8}\.? \d{1,2}\b(?:, \d{4}\b)?))(?:\s?г\.)?\s+(.*)$"#
    )
    /// The last amount of a line: with groups of thousands or without, a sign
    /// before or after it, and a currency.
    private static func last(spaced: Bool) -> NSRegularExpression? {
        let currency = #"(?:€|\$|£|₴|₺|₽|zł|лв\.?|грн\.?|Kč|Ft|kr\.?|lei|(?:EUR|USD|GBP|BGN|PLN|CZK|RON|SEK|NOK|DKK|CHF|HUF|RSD|UAH|TRY|CAD|AUD)\b)"#
        let group = spaced ? #"[.,'’ \x{A0}\x{202F}]"# : #"[.,'’\x{A0}\x{202F}]"#
        return try? NSRegularExpression(pattern:
            #"(?:^|(?<=\s))(\(|[-+−–]\s?)?"# + currency + #"?\s?([-+−–])?((?:\d{1,3}(?:"# + group + #"\d{3})+|\d+)[.,]\d{2})(?!\d)\s?([-+−–)])?\s?"#
            + currency + #"?\s?((?:CR|DR|Cr|Dr|Кт|Дт|H|S)\b\.?)?\s*$"#
        )
    }
    private static let lastPlain = last(spaced: false)
    private static let lastSpaced = last(spaced: true)
    /// What's left on a day isn't something that happened.
    private static let balanceWords = try? NSRegularExpression(
        pattern: #"\b(?:balance|brought forward|carried forward|(?:end|anfangs|schluss|konto)?saldo|solde|kontostand|салдо|наличност|остаток|залишок|bakiye|stav|zůstatek|egyenleg|sold)\b"#,
        options: .caseInsensitive
    )

    private static func entries(in text: String, spaced: Bool) -> (entries: [Entry], others: [Decimal]) {
        guard let day, let last = spaced ? lastSpaced : lastPlain else { return ([], []) }
        var entries: [Entry] = []
        var others: [Decimal] = []
        var room = 0
        for line in text.components(separatedBy: .newlines) where line.count <= 300 {
            let source = line as NSString
            let whole = NSRange(location: 0, length: source.length)
            let dated = day.firstMatch(in: line, range: whole)
            var rest = dated.map { source.substring(with: $0.range(at: 2)) } ?? line
            // The day it was booked, after the day it happened.
            if dated != nil, let second = day.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
                rest = (rest as NSString).substring(with: second.range(at: 2))
            }
            var amounts: [Amount] = []
            while amounts.count < 5, let match = last.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
                guard let amount = amount(match, in: rest as NSString) else { break }
                amounts.append(amount)
                rest = (rest as NSString).substring(to: match.range.location)
            }
            rest = rest.trimmingCharacters(in: .whitespaces)
            let isBalance = balanceWords?.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) != nil
            if let dated, !amounts.isEmpty, !isBalance {
                entries.append(Entry(day: source.substring(with: dated.range(at: 1)), about: rest, amounts: amounts))
                room = 3
            } else {
                others += amounts.map(\.signed)
                // The rest of what it was, on lines of its own.
                if amounts.isEmpty, dated == nil, room > 0, !rest.isEmpty, rest.count <= 90, !rest.hasPrefix("[Page "), !entries.isEmpty {
                    entries[entries.count - 1].about += " " + rest
                    room -= 1
                } else if !rest.isEmpty || !amounts.isEmpty {
                    room = 0
                }
            }
        }
        return (entries, others)
    }

    private static func amount(_ match: NSTextCheckingResult, in line: NSString) -> Amount? {
        func part(_ index: Int) -> String {
            match.range(at: index).location == NSNotFound ? "" : line.substring(with: match.range(at: index)).trimmingCharacters(in: .whitespaces)
        }
        let digits = part(3)
        let mark = digits[digits.index(digits.endIndex, offsetBy: -3)]
        let whole = digits.dropLast(3)
        // "1.250.00" and "1,250,00" are nothing anyone prints.
        guard !whole.contains(mark), let value = Decimal(string: whole.filter(\.isNumber) + "." + digits.suffix(2)) else { return nil }
        let marks = part(1) + part(2) + part(4)
        let letters = part(5).lowercased()
        if !letters.isEmpty {
            return Amount(value: value, sign: ["cr", "cr.", "h", "h.", "кт", "кт."].contains(letters) ? 1 : -1, isMarked: true)
        }
        let isNegative = marks.contains { "-−–(".contains($0) }
        return Amount(value: value, sign: isNegative ? -1 : marks.contains("+") ? 1 : 0, isMarked: false)
    }

    // MARK: - What the numbers are

    private typealias Columns = (names: [String], values: [[String]])

    /// Every balance is the one before it and the amount, or without it:
    /// then it's sure which number is which, and what came in or went out.
    private static func byBalance(_ entries: [Entry], others: [Decimal]) -> Columns? {
        let count = entries.map(\.amounts.count).min() ?? 0
        guard count >= 2 else { return nil }
        for balance in 0..<count {
            for amount in 0..<count where amount != balance {
                let left = entries.map { $0.amounts[balance].signed }
                let moved = entries.map { $0.amounts[amount].value }
                // The oldest first, or the latest.
                for isForward in [true, false] {
                    var changes: [Decimal?] = Array(repeating: nil, count: entries.count)
                    var holds = true
                    for index in 1..<entries.count {
                        let at = isForward ? index : index - 1
                        let change = isForward ? left[index] - left[index - 1] : left[index - 1] - left[index]
                        guard abs(change) == moved[at] else {
                            holds = false
                            break
                        }
                        changes[at] = change
                    }
                    // Amounts of nothing would hold for any balance.
                    guard holds, moved.contains(where: { $0 != 0 }) else { continue }
                    let first = isForward ? 0 : entries.count - 1
                    let sign = entries[first].amounts[amount].sign
                    if sign != 0 {
                        changes[first] = entries[first].amounts[amount].signed
                    } else {
                        // What there was before it, printed somewhere.
                        let cameIn = others.contains(left[first] - moved[first]), wentOut = others.contains(left[first] + moved[first])
                        guard cameIn != wentOut else { return nil }
                        changes[first] = cameIn ? moved[first] : -moved[first]
                    }
                    return inAndOut(changes.map { $0 ?? 0 })
                }
            }
        }
        return nil
    }

    /// One amount on each line, some with a sign or a letter for it.
    private static func bySign(_ entries: [Entry], unspaced: Bool) -> Columns? {
        // Where a space may be part of a number, only a balance tells.
        guard !unspaced, entries.allSatisfy({ $0.amounts.count == 1 }) else { return nil }
        let amounts = entries.map { $0.amounts[0] }
        // "12 204,55" may be the end of a name and 204,55 or one amount.
        guard !entries.contains(where: { $0.about.range(of: #"(?:^|\s)\d{1,3}$"#, options: .regularExpression) != nil }) else { return nil }
        if amounts.contains(where: \.isMarked) {
            // Those without a letter are the other kind than those with one.
            let marked = Set(amounts.filter(\.isMarked).map(\.sign))
            let other = marked.count == 1 ? -(marked.first ?? 0) : 0
            guard other != 0 || amounts.allSatisfy(\.isMarked) else { return nil }
            return inAndOut(amounts.map { $0.isMarked ? $0.signed : $0.value * Decimal(other) })
        }
        guard amounts.contains(where: { $0.sign != 0 }) else { return nil }
        return (["Amount"], amounts.map { [ColumnFigures.text($0.signed)] })
    }

    private static func inAndOut(_ changes: [Decimal]) -> Columns {
        (["Money out", "Money in"], changes.map { $0 < 0 ? [ColumnFigures.text(-$0), ""] : ["", ColumnFigures.text($0)] })
    }

    /// The days as "2026-03-14" when it's clear which is the month, with the
    /// year the statement is of where the lines leave it out.
    private static func days(of written: [String], in text: String) -> [String] {
        let years = Set((try? NSRegularExpression(pattern: #"(?<!\d)20\d\d(?!\d)"#))?.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).flatMap { Int(text[$0]) } } ?? [])
        if let days = ColumnFigures.days(in: written) { return days }
        // One year only: over New Year, it isn't said which.
        guard years.count == 1, let year = years.first else { return written }
        let full = written.map { day in
            let mark = day.contains("/") ? "/" : day.contains(".") ? "." : day.contains("-") ? "-" : " "
            return day.trimmingCharacters(in: CharacterSet(charactersIn: ".")) + mark + String(year)
        }
        return ColumnFigures.days(in: full) ?? written
    }
}
