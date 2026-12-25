//
//  Arithmetic.swift
//  LocalMind
//
//  The sums a message asks for, worked out here. A small language model
//  answers "4,837 × 269" with a number that looks right and isn't, and says it
//  as firmly as everything else. The exact result goes along with the
//  question, whatever model answers and whether or not it can use tools.
//

import Foundation

nonisolated enum Arithmetic {
    /// The most worked out for one message.
    static let limit = 5

    /// Goes with a question that has sums in it, converts units or asks about
    /// days on the calendar or the time somewhere; nil when there is nothing to work out.
    /// `tables` is what `TableQuestions` found for it, `earlier` the
    /// questions before it, for "And in London?", `plans` what
    /// `CalendarQuestions` looked up and `emails` what `MailboxQuestions`
    /// and `ChatLogQuestions` did.
    static func note(
        for message: String, after earlier: [String] = [], tables: [String] = [], plans: [String] = [], emails: [String] = [],
        today: Date = Date()
    ) -> String? {
        let text = ComposerAttachment.split(message).text
        let results = figures(for: message, after: earlier, tables: tables, today: today)
        let clock = WorldClock.results(in: text, after: earlier, now: today)
        let notes = [
            results.isEmpty ? "" : "Worked out exactly by a calculator, for you to answer from instead of adding anything up yourself: \(results.joined(separator: "; ")).",
            plans.isEmpty ? "" : "Looked up in the calendar, repeating events included, for you to answer from: \(plans.joined(separator: ". ")).",
            emails.isEmpty ? "" : "Looked up in the files, for you to answer from: \(emails.joined(separator: ". ")).",
            clock.isEmpty ? "" : "From this Mac's clock: \(clock.joined(separator: "; ")).",
        ].filter { !$0.isEmpty }
        return notes.isEmpty ? nil : "\n\n(" + notes.joined(separator: " ") + ")"
    }

    /// What was worked out for a question, a line each, as it's shown under
    /// the answer. Not the time, which would be another by then.
    static func figures(for message: String, after earlier: [String] = [], tables: [String] = [], today: Date = Date()) -> [String] {
        let text = ComposerAttachment.split(message).text
        return tables + results(in: text) + UnitSums.results(in: text) + DateSums.results(in: text, after: earlier, today: today)
    }

    /// Each sum in the text with its result: "4837 * 269 = 1301153".
    static func results(in text: String) -> [String] {
        // Every other part between ``` marks is code.
        let prose = text.components(separatedBy: "```").enumerated()
            .filter { $0.offset.isMultiple(of: 2) }.map(\.element).joined(separator: "\n")
        guard prose.contains(where: \.isNumber), prose.count <= 20_000 else { return [] }
        var found: [String] = []
        for result in shares(in: prose) + sharesElsewhere(in: prose) + sums(in: prose) where !found.contains(result) && found.count < limit {
            found.append(result)
        }
        return found
    }

    // MARK: - Percentages

    private static let amount = #"(\d[\d,]*(?:\.\d+)?)"#

    /// "15% от 80", "19 Prozent von 1.249,99", "15 % de 2 500".
    private static let shareElsewhere = try? NSRegularExpression(
        pattern: #"(?<![\w.,])(\d+(?:[.,]\d+)?)\s?(?:%|процент\p{L}*|prozent|pro ?cent[aeiuo]?|pour ?cent|por ciento|por cento|per cento)\s+"#
            + #"(?:от|из|від|од|von|vom|der|de|des|du|del|della|dei|di|do|da|van|af|av|od|ze?|din)\s+(?:\p{Sc}\s?)?"#
            + #"(\d{1,3}(?:[ \x{00A0}\x{202F}]\d{3})+(?:,\d+)?|\d[\d.,]*)(?![\w%])(?!\s?(?:%|\d))"#,
        options: .caseInsensitive
    )

    private static func sharesElsewhere(in text: String) -> [String] {
        (shareElsewhere?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { match in
            func group(_ index: Int) -> String { Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
            guard let percent = numberElsewhere(group(1)), let whole = numberElsewhere(group(2)),
                  let part = exact(percent * whole / 100) else { return nil }
            return "\(written(percent))% of \(written(whole)) = \(written(part))"
        }
    }

    /// "1.249,99", "2 500" and "56,7"; nil for "1.200" and "1,200", which are
    /// a thousand and more in one country and little over one in the next.
    static func numberElsewhere(_ text: String) -> Decimal? {
        var text = text.filter { !$0.isWhitespace }
        while let last = text.last, last == "." || last == "," { text.removeLast() }
        guard text.range(of: #"^[1-9]\d{0,2}[.,]\d{3}$"#, options: .regularExpression) == nil else { return nil }
        if text.range(of: #"^\d{1,3}(\.\d{3})+(,\d+)?$"#, options: .regularExpression) != nil { text.removeAll { $0 == "." } }
        return signedNumber(text)
    }

    /// "15% of 80", "a 20% tip on 86.40", "30% off 59.99".
    private static let share = try? NSRegularExpression(
        pattern: #"(?<![\w.,])\#(amount)\s?(?:%|percent|per cent)\s+(?:([a-z]+)\s+)?(of|on|off)\s+(?:the\s+|a\s+)?(?:\p{Sc}\s?)?\#(amount)(?![\w%]|[.,]\d)(?!\s?(?:%|percent|thousand\b|million|billion|bn\b)|\s\d{3}\b)"#,
        options: .caseInsensitive
    )

    private static func shares(in text: String) -> [String] {
        (share?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { match in
            func group(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
            guard let percent = group(1).flatMap(number), let whole = group(4).flatMap(number),
                  let part = exact(percent * whole / 100) else { return nil }
            let said = "\(written(percent))% of \(written(whole)) = \(written(part))"
            // "A 20% discount on 50" is taken off as well.
            let isTakenOff = ["discount", "reduction", "rebate", "saving"].contains(group(2)?.lowercased() ?? "")
            switch isTakenOff ? "off" : group(3)?.lowercased() {
            case "off": return said + ", which taken off leaves \(written(whole - part))"
            case "on": return said + ", which added on makes \(written(whole + part))"
            default: return said
            }
        }
    }

    // MARK: - Sums

    private static let sum = try? NSRegularExpression(
        pattern: #"(?<![\w.,/:%–-])[(\d][\d.,()+*/×÷·^xX\x{2212}\x{00A0} -]*[\d)](?![\w%]|[.,:/–-]\d)"#
    )

    /// What comes before a sum someone wants done.
    private static let cue = #"(?i)(?:\b(?:what|much)\s+is|\b(?:sum|product|quotient|difference|result|value)\s+of|what[’']?s|whats|calculate|compute|work out|solve|evaluate|equals?|сметни|пресметни|колко е|ist|berechne|font|fait|calcula)[:\s]*$"#

    private static func sums(in text: String) -> [String] {
        (sum?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let candidate = String(text[range])
            guard let tokens = tokens(of: candidate, in: text), tokens.contains(where: \.isOperator) else { return nil }
            // "24/7", "10-12", "1920x1080" and "3 / 4 cup" aren't questions:
            // without spaces and a times or plus, something has to ask.
            let before = text[..<range.lowerBound]
            let after = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let isAsked = before.range(of: cue, options: .regularExpression) != nil
                || after.hasPrefix("=")
                || (before.allSatisfy(\.isWhitespace) && after.allSatisfy { "?=.!".contains($0) })
            let isPlainlyASum = candidate.range(of: #"[\d)] [+*×xX÷^·] [\d(]"#, options: .regularExpression) != nil
            guard isAsked || isPlainlyASum, !isDate(candidate), !isPartOfMore(before: before, after: after) else { return nil }
            var reader = Reader(tokens: tokens)
            guard let value = reader.result() else { return nil }
            let sum = tokens.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
            return "\(sum) \(reader.isRounded ? "≈" : "=") \(written(value))"
        }
    }

    /// "a - 3 + 4" and "3 + 4 * y" are algebra: the part with numbers alone
    /// isn't what is being asked, and "3 + 4 = 7" would be wrong in it.
    private static func isPartOfMore(before: Substring, after: String) -> Bool {
        let line = before.reversed().prefix { !$0.isNewline }
        if let last = line.first(where: { !$0.isWhitespace }), "+-*/^×÷·\u{2212}".contains(last) {
            // A dash that begins the line is a list's.
            return line.filter { !$0.isWhitespace }.count > 1
        }
        // "3 + 4 million" isn't 7.
        return after.range(of: #"^(?:[-+*/^×÷·\x{2212}]|(?:thousand|million|billion|bn)\b)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isDate(_ text: String) -> Bool {
        // A phone number too: 555-123-4567.
        text.range(of: #"^\d{1,4}([-/.])\d{1,2}\1\d{1,4}$|^\d+(-\d+){2,}$"#, options: .regularExpression) != nil
    }

    private enum Token {
        case number(Decimal)
        case mark(Character)

        var isOperator: Bool {
            if case .mark(let mark) = self { return mark != "(" && mark != ")" }
            return false
        }

        var text: String {
            switch self {
            case .number(let value): return Arithmetic.written(value)
            case .mark(let mark): return String(mark)
            }
        }
    }

    private static func tokens(of text: String, in message: String) -> [Token]? {
        // With a decimal comma in it, "1,250 + 3,4" may have another.
        let hasDecimalComma = text.range(of: #"(?<![\d,.])(?:\d+,(?!\d{3}(?!\d))\d|0,\d|\d{1,3}(?:\.\d{3})+,\d)"#, options: .regularExpression) != nil
        var tokens: [Token] = []
        var rest = text[...]
        while let next = rest.first {
            if next.isWhitespace { rest.removeFirst(); continue }
            if next.isNumber {
                let digits = rest.prefix { $0.isNumber || $0 == "." || $0 == "," }
                guard let value = hasDecimalComma ? numberElsewhere(String(digits)) : number(String(digits), in: message) else { return nil }
                // Two numbers in a row are a phone number or a list.
                if case .number = tokens.last { return nil }
                tokens.append(.number(value))
                rest = rest[digits.endIndex...]
                continue
            }
            let isSpaced = rest.startIndex > text.startIndex && text[text.index(before: rest.startIndex)].isWhitespace
            rest.removeFirst()
            switch next {
            case "x", "X":
                // "7x - 4" has an unknown in it, "7 x 4" and "7x4" don't.
                guard rest.first?.isWhitespace == isSpaced,
                      let follows = rest.first(where: { !$0.isWhitespace }), follows.isNumber || follows == "(" else { return nil }
                tokens.append(.mark("*"))
            case "×", "·": tokens.append(.mark("*"))
            case "*" where rest.first == "*":
                rest.removeFirst()
                tokens.append(.mark("^"))
            case "÷": tokens.append(.mark("/"))
            case "\u{2212}": tokens.append(.mark("-"))
            case "+", "-", "*", "/", "^", "(", ")": tokens.append(.mark(next))
            default: return nil
            }
        }
        return tokens
    }

    /// "1,234.5" or "2,5"; nil for "1.2.3" and "1,2,3".
    private static func number(_ text: String) -> Decimal? {
        var text = text
        if text.range(of: #"^\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil, !text.hasPrefix("0,") {
            text.removeAll { $0 == "," }
        } else if text.range(of: #"^\d+,\d+$"#, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: ",", with: ".")
        }
        guard text.count <= 30, text.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A number in a message: 1250 for the "1.250" of "Was ist 1.250,50 + 3",
    /// and nil for the "1.250" of "Was ist 1.250 + 3" or of no words at all.
    /// Only in English is it surely little over one.
    static func number(_ text: String, in message: String) -> Decimal? {
        if message.range(of: english, options: .regularExpression) != nil { return signedNumber(text) }
        let isElsewhere = message.range(of: notEnglish, options: .regularExpression) != nil
        if text.range(of: isElsewhere ? #"^-?[1-9]\d{0,2}[.,]\d{3}$"# : #"^-?[1-9]\d{0,2}\.\d{3}$"#, options: .regularExpression) != nil { return nil }
        return signedNumber(text) ?? numberElsewhere(text)
    }

    private static let english = #"(?i)\b(?:what|whats|how|the|convert|calculate|compute|evaluate|solve|please|to|into|and)\b"#
    private static let notEnglish = #"(?i)[\p{L}&&[^\x00-\x7F]]|\b(?:wie|was|ist|sind|und|berechne|rechne|combien|font|fait|calcule|calcula|calcular|cuanto|cuantos|quanto|quanti|es|son|hoeveel|ile|jest)\b"#

    /// "-40" and "1,200" as numbers.
    static func signedNumber(_ text: String) -> Decimal? {
        text.hasPrefix("-") ? number(String(text.dropFirst())).map { -$0 } : number(text)
    }

    /// A number as it's written: 1200.5, without a comma or an exponent.
    static func plain(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    /// Works a sum out in the order everyone learned at school, or not at
    /// all: nil when it doesn't add up to a sum, or its result has more
    /// digits than can be held exactly.
    private struct Reader {
        let tokens: [Token]
        var index = 0
        /// Something didn't come out even, like 1 / 3.
        var isRounded = false

        init(tokens: [Token]) { self.tokens = tokens }

        mutating func result() -> Decimal? {
            guard let value = terms(), index == tokens.count else { return nil }
            return value
        }

        private mutating func take(_ marks: String) -> Character? {
            guard index < tokens.count, case .mark(let mark) = tokens[index], marks.contains(mark) else { return nil }
            index += 1
            return mark
        }

        private mutating func terms() -> Decimal? {
            guard var value = factors() else { return nil }
            while let mark = take("+-") {
                guard let next = factors(), let sum = combine(value, next, mark) else { return nil }
                value = sum
            }
            return value
        }

        private mutating func factors() -> Decimal? {
            guard var value = signed() else { return nil }
            while let mark = take("*/") {
                guard let next = signed(), let product = combine(value, next, mark) else { return nil }
                value = product
            }
            return value
        }

        private mutating func signed() -> Decimal? {
            if take("-") != nil { return signed().map { -$0 } }
            guard let base = single() else { return nil }
            guard take("^") != nil else { return base }
            guard let power = signed(), power >= 0, power <= 200,
                  let times = Int(NSDecimalNumber(decimal: power).stringValue) else { return nil }
            var value = Decimal(1)
            for _ in 0..<times {
                guard let next = combine(value, base, "*") else { return nil }
                value = next
            }
            return value
        }

        private mutating func single() -> Decimal? {
            if take("(") != nil {
                guard let value = terms(), take(")") != nil else { return nil }
                return value
            }
            guard index < tokens.count, case .number(let value) = tokens[index] else { return nil }
            index += 1
            return value
        }

        private mutating func combine(_ first: Decimal, _ second: Decimal, _ mark: Character) -> Decimal? {
            var first = first, second = second, result = Decimal()
            let error: Decimal.CalculationError
            switch mark {
            case "+": error = NSDecimalAdd(&result, &first, &second, .plain)
            case "-": error = NSDecimalSubtract(&result, &first, &second, .plain)
            case "*": error = NSDecimalMultiply(&result, &first, &second, .plain)
            default:
                guard second != 0 else { return nil }
                error = NSDecimalDivide(&result, &first, &second, .plain)
            }
            // A Decimal has 38 digits and doesn't always say when it drops
            // some: past this, those before the point wouldn't all be right.
            guard error == .noError || error == .lossOfPrecision, abs(result) < Arithmetic.largest else { return nil }
            if Arithmetic.rounded(result) != result { isRounded = true }
            return result
        }
    }

    fileprivate static let largest = Decimal(sign: .plus, exponent: 28, significand: 1)

    private static func exact(_ value: Decimal) -> Decimal? { value.isNaN || abs(value) >= largest ? nil : value }

    fileprivate static func rounded(_ value: Decimal) -> Decimal {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, 8, .plain)
        return result
    }

    fileprivate static func written(_ value: Decimal) -> String {
        plain(rounded(value))
    }
}
