//
//  AskedTime.swift
//  LocalMind
//
//  The time a question about a table's rows is about, beyond the periods of
//  `AskedPeriod`: "on 5 March", "since March", "from January to April". Those
//  were taken for the month alone, and its total was given as the answer.
//

import Foundation

nonisolated struct AskedTime: Equatable {
    /// Whether there are periods to compare the rows with.
    var isEmpty: Bool { spans.isEmpty }
    /// Whether it speaks of a time that wasn't understood: what is added up
    /// then has to say that it's of all the rows.
    let isUnclear: Bool
    private var spans: [Span]

    /// A year, a month or a day. Without its year, it's the last there was.
    private struct Point: Equatable {
        var year: Int?
        var month: Int?
        var day: Int?
    }

    private enum Span: Equatable {
        case known(AskedPeriod)
        case within(Point), since(Point), after(Point), before(Point), until(Point)
        case between(Point, Point)
    }

    init(in question: String, today: Date = Date(), calendar: Calendar = .current) {
        // 3/4/2026 is in March or in April, and not all of 2026.
        let (text, isUnsure) = Self.withDaysInOrder(question)
        let words = Self.words(of: text)
        var here = Calendar(identifier: .gregorian)
        here.timeZone = calendar.timeZone
        let isAboutQuarter = words.contains { Self.quarters.contains($0.text) }
        let found = isUnsure ? [] : (isAboutQuarter ? nil : Self.named(in: words, year: here.component(.year, from: today), month: here.component(.month, from: today)))
            ?? Self.recent(in: words, today: today, calendar: calendar)
        spans = found ?? []
        isUnclear = spans.isEmpty && (found != nil || !Self.timeWords.isDisjoint(with: words.map(\.text)))
    }

    /// "Friday", "März", "Christmas"
    static func isTime(_ word: String) -> Bool {
        let word = MonthNames.folded(word)
        return timeWords.contains(word) || quarters.contains(word) || MonthNames.elsewhere[word] != nil
    }

    /// The periods, for rows of these days: "March" is one for each year
    /// that has any.
    func periods(for days: [String], today: Date = Date(), calendar: Calendar = .current) -> [AskedPeriod] {
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        let current = String(format: "%04d-%02d-%02d", now.year ?? 0, now.month ?? 0, now.day ?? 0)
        let latest = days.lazy.filter { !$0.isEmpty && $0 <= current }.max() ?? current

        func dated(_ point: Point) -> Point {
            guard point.year == nil, let year = Int(latest.prefix(4)) else { return point }
            var point = point
            point.year = String(format: "-%02d-%02d", point.month ?? 1, point.day ?? 1) <= latest.dropFirst(4) ? year : year - 1
            return point
        }
        func edge(_ point: Point, _ month: Int, _ day: Int) -> String {
            String(format: "%04d-%02d-%02d", point.year ?? 0, point.month ?? month, point.day ?? day)
        }
        func said(_ point: Point) -> String {
            guard let month = point.month else { return String(point.year ?? 0) }
            return point.day == nil ? "\(Day.months[month - 1]) \(point.year ?? 0)" : edge(point, 1, 1)
        }
        let start = "0000-00-00", end = "9999-99-99"

        return spans.flatMap { span -> [AskedPeriod] in
            switch span {
            case .known(let period): return [period]
            case .within(let point):
                if point.day == nil, point.year == nil, let month = point.month {
                    let anyYear = AskedPeriod(name: "in \(Day.months[month - 1])", first: String(format: "-%02d", month), last: String(format: "-%02d", month))
                    let years = Set(days.filter(anyYear.contains).compactMap { Int($0.prefix(4)) })
                    guard years.count > 1 else { return [anyYear] }
                    return years.sorted(by: >).prefix(3).map { year in
                        let point = Point(year: year, month: month)
                        return AskedPeriod(name: "in \(said(point))", first: edge(point, 1, 1), last: edge(point, 12, 31))
                    }
                }
                let point = dated(point)
                return [AskedPeriod(name: (point.day == nil ? "in " : "on ") + said(point), first: edge(point, 1, 1), last: edge(point, 12, 31))]
            case .since(let point):
                let point = dated(point)
                return [AskedPeriod(name: "from \(said(point)) on", first: edge(point, 1, 1), last: end)]
            case .after(let point):
                var last = dated(point)
                let name = "after \(said(last))"
                last.month = last.month ?? 12
                // The 32nd is before the next month's first.
                last.day = (last.day ?? 31) + 1
                return [AskedPeriod(name: name, first: edge(last, 1, 1), last: end)]
            case .before(let point):
                var first = dated(point)
                let name = "before \(said(first))"
                first.month = first.month ?? 1
                first.day = (first.day ?? 1) - 1
                return [AskedPeriod(name: name, first: start, last: edge(first, 1, 1))]
            case .until(let point):
                let point = dated(point)
                return [AskedPeriod(name: "until \(said(point))", first: start, last: edge(point, 12, 31))]
            case .between(let first, let second):
                var first = first, second = second
                // "From November to January 2026" begins the year before.
                let turns = (first.month ?? 1, first.day ?? 1) > (second.month ?? 12, second.day ?? 31)
                if first.year == nil, second.year == nil { first = dated(first) }
                if first.year == nil { first.year = second.year.map { turns ? $0 - 1 : $0 } }
                if second.year == nil { second.year = first.year.map { turns ? $0 + 1 : $0 } }
                let from = edge(first, 1, 1), to = edge(second, 12, 31)
                guard from <= to else { return [] }
                return [AskedPeriod(name: "from \(said(first)) to \(said(second))", first: from, last: to)]
            }
        }
    }

    // MARK: - Words

    private struct Word {
        /// Folded, or "-" for a dash between two of them.
        let text: String
        let isCapital: Bool
        var number: Int? { text.count <= 2 ? Int(text) : nil }
        var year: Int? { text.count == 4 && (text.hasPrefix("19") || text.hasPrefix("20")) ? Int(text) : nil }
        /// "5", "5th", "1er", "5-ти"
        var day: Int? {
            let digits = text.prefix { $0.isASCII && $0.isNumber }
            guard (1...2).contains(digits.count), let day = Int(digits), (1...31).contains(day) else { return nil }
            return ["", "st", "nd", "rd", "th", "er", "o", "ти", "ви", "ри", "ми"].contains(text.dropFirst(digits.count)) ? day : nil
        }
    }

    private static func words(of question: String) -> [Word] {
        var words: [Word] = []
        var current = ""
        func end() {
            if !current.isEmpty { words.append(Word(text: MonthNames.folded(current), isCapital: current.first?.isUppercase == true)) }
            current = ""
        }
        for character in question.prefix(1_000) {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else {
                end()
                if "-–—".contains(character) { words.append(Word(text: "-", isCapital: false)) }
            }
        }
        end()
        return words
    }

    private static let numeric = try? NSRegularExpression(pattern: #"(?<![\d.,/])(\d{1,2})([./])(\d{1,2})\2(20\d\d|\d\d)(?!\d|[.,/]\d)"#)

    /// "05.03.2026" as "2026-03-05", and whether there's a date that may be
    /// either of two.
    private static func withDaysInOrder(_ question: String) -> (text: String, isUnsure: Bool) {
        var text = String(question.prefix(1_000))
        for match in (numeric?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).reversed() {
            func group(_ index: Int) -> Int { Range(match.range(at: index), in: text).flatMap { Int(text[$0]) } ?? 0 }
            guard let range = Range(match.range, in: text) else { continue }
            let (first, second, year) = (group(1), group(3), group(4))
            let isDayFirst = text[range].contains(".") || first > 12
            guard isDayFirst || second > 12 || first == second else { return (text, true) }
            let (day, month) = isDayFirst ? (first, second) : (second, first)
            text.replaceSubrange(range, with: String(format: "%04d-%02d-%02d", year < 100 ? 2000 + year : year, month, day))
        }
        return (text, false)
    }

    private static func list(_ words: String) -> Set<String> { Set(words.split(separator: " ").map { MonthNames.folded(String($0)) }) }

    private static let english = list("how what the did much many which show my were from")
    private static let shortMonths = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// What tells a month where the word may be a verb, or someone called Jan.
    private static let beforeMonth = list("in during since until till before after last this past")
    private static let lasts = list("last past letzten letzter letztem vergangenen миналия миналият последния dernier vorige afgelopen zeszłym прошлом")
    private static let these = list("this diesen diesem този este questo deze tym этом")
    private static let lastsAfter = list("dernier passé pasado último scorso passado")

    /// A part of what follows, whose total isn't that of the whole.
    private static let parts = list("early mid late beginning start end first second third fourth half middle week weeks weekend days anfang mitte ende hälfte woche "
        + "début mi fin milieu moitié semaine principios finales mediados mitad semana inizio fine metà settimana начало началото края край средата половината седмица седмици "
        + "początku końcu połowie eind begin helft конце начале середине")
    private static let beginnings = list("beginning start anfang begin début principios inizio начало началото początku начала")
    private static let articles = list("the of de di del della la le el il den dem der des du d l zum am na на month year месец")
    private static let ranging = list("to through thru until till - bis a au al hasta fino ate até do до по tot")
    private static let and = list("and und et y e i en и та і")
    private static let betweens = list("between zwischen entre tra fra tussen między mezi между між")
    private static let comparing = list("compare compared comparing versus vs change changed difference increase decrease grow grew more less higher lower")
    private static let sinces = list("since seit ab depuis desde dal dalla sinds vanaf siden sedan od откакто с від з")
    private static let afters = list("after nach après después dopo depois след после після")
    private static let befores = list("before vor avant antes prima преди voor przed перед")
    private static let untils = list("until till by bis jusqu hasta fino até tot do до")
    private static let ons = list("on onward onwards насам")
    private static let counted = list("time times row rows item items trip trips visit visits day days week weeks month months people percent")
    /// "Over 2000 euros" isn't about a year.
    private static let amounts = list("over above under below than least most about around € euro euros eur dollars usd pounds gbp bucks лева лв евро")

    /// The days, months and years a question names; nil where there are none,
    /// and none where it isn't clear what is said of them.
    private static func named(in words: [Word], year thisYear: Int, month thisMonth: Int) -> [Span]? {
        // "Q3 2026"
        guard !words.contains(where: { $0.text.count == 2 && $0.text.first == "q" && $0.text.last?.isNumber == true }) else { return nil }
        let isEnglish = words.contains { english.contains($0.text) }
        var points: [(point: Point, from: Int, to: Int)] = []

        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index].text : "" }
        func joins(_ word: String) -> Bool { ranging.contains(word) || and.contains(word) }
        func month(at index: Int) -> Int? {
            guard words.indices.contains(index) else { return nil }
            let (text, isCapital) = (words[index].text, words[index].isCapital)
            if text.count > 3, let month = Day.months.firstIndex(where: { $0.lowercased() == text }) { return month + 1 }
            if text.count == 3 || text == "sept", let month = shortMonths.firstIndex(of: String(text.prefix(3))), isEnglish || text != "may" {
                let before = word(index - 1), after = index + 1 < words.count ? words[index + 1] : nil
                let isInRange = (points.last?.to == index - 1 && joins(before)) || (["from", "between"].contains(before) && joins(word(index + 1)))
                if after?.year != nil || (after?.day != nil && (text != "may" || isCapital)) || (index > 0 && words[index - 1].day != nil)
                    || beforeMonth.contains(before) || isInRange || (text == "may" && isCapital && ["for", "of", "and"].contains(before)) { return month + 1 }
            }
            return isEnglish ? nil : MonthNames.elsewhere[text]
        }
        /// "2026-03-05", taken apart at its dashes.
        func isoDay(at index: Int) -> Point? {
            guard index + 4 < words.count, let year = words[index].year, word(index + 1) == "-", word(index + 3) == "-",
                  let month = words[index + 2].number, let day = words[index + 4].number, (1...12).contains(month), (1...31).contains(day) else { return nil }
            return Point(year: year, month: month, day: day)
        }

        var index = 0
        while index < words.count {
            let start = index
            var point: Point?
            if let day = isoDay(at: index) {
                point = day
                index += 5
            } else if let day = words[index].day, let month = month(at: index + 1) {
                point = Point(month: month, day: day)
                index += 2
            } else if let day = words[index].day, ["of", "de", "di"].contains(word(index + 1)), let month = month(at: index + 2) {
                point = Point(month: month, day: day)
                index += 3
            } else if let month = month(at: index) {
                point = Point(month: month)
                index += 1
                if index < words.count, let day = words[index].day, !counted.contains(word(index + 1)) {
                    point?.day = day
                    index += 1
                }
            } else if let year = words[index].year, !amounts.contains(word(index - 1)), !amounts.contains(word(index + 1)) {
                point = Point(year: year)
                index += 1
            }
            guard var found = point else {
                index += 1
                continue
            }
            if found.year == nil {
                let next = articles.contains(word(index)) ? index + 1 : index
                if next < words.count, let year = words[next].year {
                    found.year = year
                    index = next + 1
                }
            }
            points.append((found, start, index))
        }
        guard !points.isEmpty else { return nil }

        // "March last year", "last December", "marzo del año pasado"
        for place in points.indices where points[place].point.year == nil {
            // Next to it, and not "more in March than last year".
            let after = words[points[place].to...].drop { articles.contains($0.text) || $0.text == "in" }.prefix(2)
            let earlier = words[..<points[place].from].suffix(3)
            let around = [after, earlier.dropLast(), earlier.suffix(2)].map { " " + $0.map(\.text).joined(separator: " ") + " " }
            let month = points[place].point.month ?? 1
            if let year = around.lazy.compactMap({ AskedPeriod.yearSaid(in: $0, this: thisYear) }).first {
                points[place].point.year = year
            } else if lasts.contains(word(points[place].from - 1)) || lastsAfter.contains(word(points[place].to)) {
                points[place].point.year = month < thisMonth ? thisYear : thisYear - 1
            } else if these.contains(word(points[place].from - 1)) {
                points[place].point.year = thisYear
            }
        }
        // "In February and March 2026"
        for place in points.indices.dropLast().reversed() where points[place].point.year == nil && points[place + 1].from - points[place].to <= 2 {
            guard let year = points[place + 1].point.year, let month = points[place].point.month, let next = points[place + 1].point.month else { continue }
            points[place].point.year = month > next ? year - 1 : year
        }

        /// The word before a place, past "the" and "of", and where it is.
        func before(_ place: Int) -> (text: String, at: Int) {
            var at = place - 1
            while at >= 0, articles.contains(words[at].text) { at -= 1 }
            return (word(at), at)
        }
        let compares = words.contains { comparing.contains($0.text) }

        if points.count == 1 {
            let (point, from, to) = points[0]
            let said = before(from)
            // "From 1 to 9 March", "March 1-9"
            if point.day != nil {
                let isPair = { (joint: String, before: String) in ranging.contains(joint) || (and.contains(joint) && betweens.contains(before)) }
                if from >= 2, let first = words[from - 2].day, isPair(word(from - 1), before(from - 2).text) {
                    return [.between(Point(year: point.year, month: point.month, day: first), point)]
                }
                if to + 1 < words.count, let last = words[to + 1].day, isPair(word(to), said.text), !counted.contains(word(to + 2)) {
                    return [.between(point, Point(year: point.year, month: point.month, day: last))]
                }
            }
            if parts.contains(said.text) {
                let half = word(said.at - 1)
                if point.month == nil, said.text == "half", half == "first" || half == "second" {
                    return [.between(Point(year: point.year, month: half == "first" ? 1 : 7), Point(year: point.year, month: half == "first" ? 6 : 12))]
                }
                let earlier = before(said.at).text
                guard beginnings.contains(said.text), sinces.contains(earlier) || earlier == "от" else { return [] }
                return [.since(point)]
            }
            // "Do" and "a" are other words in English.
            if ons.contains(word(to)), isEnglish || word(to) != "on", said.text == "from" || word(to) != "on" { return [.since(point)] }
            switch said.text {
            case "from" where point.day != nil: return [.since(point)]
            // "Receipts from March", or all since?
            case "from" where point.month != nil: return []
            case "от": return []
            case "to" where word(said.at - 1) == "up": return point.day == nil ? [] : [.until(point)]
            case _ where sinces.contains(said.text): return [.since(point)]
            case _ where afters.contains(said.text): return [.after(point)]
            case _ where befores.contains(said.text): return [.before(point)]
            // With that month, or without?
            case _ where untils.contains(said.text) && !(isEnglish && said.text == "do"): return point.day == nil ? [] : [.until(point)]
            default: return [.within(point)]
            }
        }
        if points.count == 2, !compares {
            let between = words[points[0].to..<points[1].from].map(\.text).filter { !articles.contains($0) }
            let first = before(points[0].from).text
            if between.count == 1, ranging.contains(between[0]) || (and.contains(between[0]) && betweens.contains(first)) {
                guard (points[0].point.month == nil) == (points[1].point.month == nil), !parts.contains(first) else { return [] }
                return [.between(points[0].point, points[1].point)]
            }
        }
        // Each by itself, where nothing more is said of any.
        let isPlain = points.allSatisfy { point in
            let said = before(point.from).text
            return !parts.contains(said) && !sinces.contains(said) && !afters.contains(said) && !befores.contains(said) && !betweens.contains(said)
                && (!untils.contains(said) || (isEnglish && said == "do")) && !ons.subtracting(["on"]).contains(word(point.to))
        }
        return isPlain ? points.prefix(4).map { .within($0.point) } : []
    }

    // MARK: - Counted from today

    private static let numbers: [String: Int] = {
        var result: [String: Int] = [:]
        for language in [
            "two three four five six seven eight nine ten eleven twelve", "zwei drei vier fünf sechs sieben acht neun zehn elf zwölf",
            "deux trois quatre cinq six sept huit neuf dix onze douze", "dos tres cuatro cinco seis siete ocho nueve diez once doce",
            "два три четири пет шест седем осем девет десет единадесет дванадесет",
        ] {
            for (index, word) in language.split(separator: " ").enumerated() { result[MonthNames.folded(String(word))] = index + 2 }
        }
        result[MonthNames.folded("две")] = 2
        return result
    }()

    private static let quarters = list("quarter quartal quartals trimestre тримесечие тримесечието квартал квартале")
    private static let weekdayNames = ["monday montag", "tuesday dienstag", "wednesday mittwoch", "thursday donnerstag", "friday freitag", "saturday samstag", "sunday sonntag"].map(list)

    /// "Last quarter", "the past week", "last weekend", "since last month".
    private static func recent(in words: [Word], today: Date, calendar: Calendar) -> [Span]? {
        let texts = words.map(\.text)
        let text = " " + texts.joined(separator: " ") + " "
        func has(_ phrases: String) -> Bool { phrases.components(separatedBy: "|").contains { text.contains(" " + MonthNames.folded($0) + " ") } }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = calendar.timeZone
        let now = here.dateComponents([.year, .month, .weekday], from: today)
        guard let year = now.year, let month = now.month else { return nil }
        // From Monday, 0.
        let weekday = ((now.weekday ?? 1) + 5) % 7
        func day(_ back: Int) -> String {
            let day = here.dateComponents([.year, .month, .day], from: here.date(byAdding: .day, value: -back, to: today) ?? today)
            return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        }
        func quarter(_ number: Int, _ year: Int, _ said: String = "") -> AskedPeriod {
            AskedPeriod(name: "in Q\(number) \(year)" + said, first: String(format: "%04d-%02d-01", year, number * 3 - 2), last: String(format: "%04d-%02d-31", year, number * 3))
        }

        var found: AskedPeriod?
        if texts.contains(where: quarters.contains) {
            let current = (month + 2) / 3
            if has("last quarter|previous quarter|letztes quartal|letzten quartal|vergangenen quartal|dernier trimestre|trimestre dernier|último trimestre|trimestre pasado|scorso trimestre|последното тримесечие|миналото тримесечие|прошлом квартале") {
                found = quarter(current == 1 ? 4 : current - 1, current == 1 ? year - 1 : year, " (last quarter)")
            } else if has("this quarter|dieses quartal|diesem quartal|ce trimestre|este trimestre|questo trimestre|това тримесечие|этом квартале") {
                found = quarter(current, year, " (this quarter)")
            } else if let place = texts.firstIndex(of: "quarter"), place > 0,
                      let number = [["first", "1st"], ["second", "2nd"], ["third", "3rd"], ["fourth", "4th"]].firstIndex(where: { $0.contains(texts[place - 1]) }) {
                let named = words.dropFirst(place + 1).prefix(2).lazy.compactMap(\.year).first
                found = quarter(number + 1, named ?? AskedPeriod.yearSaid(in: text, this: year) ?? (number + 1 > current ? year - 1 : year))
            } else {
                return []
            }
        } else if has("last weekend|past weekend|letztes wochenende|letzten wochenende|week end dernier|fin de semana pasado|миналия уикенд") {
            found = AskedPeriod(name: "on \(day(weekday + 2)) and \(day(weekday + 1)) (last weekend)", first: day(weekday + 2), last: day(weekday + 1))
        } else if has("ytd|year to date|since the beginning of the year|since the start of the year|seit jahresbeginn|seit anfang des jahres|depuis le début de l année|от началото на годината") {
            found = AskedPeriod(name: "from January \(year) on", first: "\(year)-01-01", last: "9999-99-99")
        } else if let place = texts.indices.first(where: { index in index > 0 && weekdayNames.contains { $0.contains(texts[index]) } }),
                  let named = weekdayNames.firstIndex(where: { $0.contains(texts[place]) }), named != weekday, has("on \(texts[place])|last \(texts[place])|am \(texts[place])|letzten \(texts[place])") {
            let then = day((weekday - named + 7) % 7)
            found = AskedPeriod(name: "on \(then) (last \(Day.weekdays[named]))", first: then, last: then)
        } else {
            // "The past week", "the last three months"
            var counted = texts.enumerated().map { place, word in
                if let number = numbers[word] { return String(number) }
                let isPast = place > 0 && texts[place - 1] == "past"
                if isPast, ["day", "week", "month"].contains(word) { return "1 \(word)" }
                return isPast && word == "year" ? "12 months" : word
            }
            // Those that are years were found before, and "over 2000 euros"
            // has none.
            if !counted.contains(where: { $0.count == 2 && $0.first == "q" }) { counted.removeAll { $0.count == 4 && Int($0) != nil } }
            let periods = AskedPeriod.periods(in: counted.joined(separator: " "), today: today, calendar: calendar)
            guard periods.count < 2 else { return periods.map(Span.known) }
            found = periods.first
        }
        guard let found else { return nil }
        // "Since last month"
        guard !texts.contains(where: { ["since", "seit", "depuis", "desde", "sinds"].contains($0) }) || found.last > "9999" else {
            return [.known(AskedPeriod(name: "from \(found.first) on", first: found.first, last: "9999-99-99"))]
        }
        return texts.contains { $0 == "before" || $0 == "until" } ? [] : [.known(found)]
    }

    /// Words for a time, whichever it is.
    private static let timeWords = list("""
        week weeks weekend weekends month months quarter year years day days recently ago since until before after spring summer autumn winter christmas easter holidays yesterday today ytd \
        monday tuesday wednesday thursday friday saturday sunday january february march april june july august september october november december jan feb apr jun jul aug sep sept oct nov dec \
        woche wochen wochenende monat monate monaten quartal jahr jahre jahren tag tage tagen seit bis vor nach frühling sommer herbst winter weihnachten ostern montag dienstag mittwoch donnerstag freitag samstag sonntag neulich \
        semaine semaines mois trimestre an ans année années jour jours depuis avant après printemps été automne hiver noël pâques lundi mardi mercredi jeudi vendredi samedi dimanche récemment \
        semana semanas mes meses año años día días desde hasta antes después primavera verano otoño invierno navidad lunes martes miércoles jueves viernes sábado domingo \
        седмица седмици уикенд уикенда месец месеца тримесечие година години ден дни откакто преди след пролетта лятото есента зимата коледа великден понеделник вторник сряда четвъртък петък събота неделя скоро
        """)
}
