//
//  DateSums.swift
//  LocalMind
//
//  "How many days until 5 June?", "what day is 14 March 2027?" and "what's
//  the date in 90 days?", counted on the calendar. The model is told today's
//  date, and then has to count months of uneven length in its head, which it
//  gets wrong by a few days more often than not.
//

import Foundation

nonisolated enum DateSums {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        // Days are counted between noons, so no clock change is in the way.
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// What a message asks about dates, worked out: "From today to Saturday,
    /// 5 June 2027 is 163 days (23 weeks and 2 days)".
    static func results(in text: String, after earlier: [String] = [], today: Date = Date(), timeZone: TimeZone = .current) -> [String] {
        let own = results(asked: text, today: today, timeZone: timeZone)
        guard own.isEmpty, text.count <= 80, text.split(whereSeparator: \.isWhitespace).count <= 7 else { return own }
        // "And until Christmas?" "А до Коледа?"
        let recent = earlier.suffix(4).filter { $0.count <= 2_000 }
        guard let counted = recent.last(where: { asksHowLong($0) || !manyDays.matches(in: MonthNames.folded($0)).isEmpty }),
              recent.reversed().prefix(while: { $0 != counted }).allSatisfy({ $0.count <= 80 }) else { return [] }
        for start in asksHowLong(counted) ? ["how many days ", "how many days until "] : ["колко дни "] {
            let found = results(asked: start + text, today: today, timeZone: timeZone)
            if !found.isEmpty { return found }
        }
        return []
    }

    private static func results(asked text: String, today: Date, timeZone: TimeZone) -> [String] {
        guard text.count <= 2_000 else { return [] }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = timeZone
        let now = here.dateComponents([.year, .month, .day], from: today)
        guard let year = now.year, let month = now.month, let day = now.day, let start = date(year, month, day) else { return [] }
        guard text.range(of: question, options: [.regularExpression, .caseInsensitive]) != nil else {
            return resultsElsewhere(in: MonthNames.folded(text), today: start)
        }

        if let moved = moved(in: text, from: start) { return [moved] }
        // A date without a year is the next one, or the last where the
        // question looks back.
        let looksBack = text.range(of: #"\b(since|ago|was)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        let (dates, isSpan) = resolved(named(in: text), in: text, today: start, looksBack: looksBack)
        if asksHowLong(text) {
            // Holidays aren't known here, nor who works on Saturdays.
            guard workingDays.matches(in: text).isEmpty else { return [] }
            if isSpan, dates.count == 2 { return ["From \(written(dates[0])) to \(written(dates[1])) is \(length(from: dates[0], to: dates[1]))"] }
            // "From Monday to 5 June": today isn't the other end.
            guard dates.count == 1, isFromToday(text, other: #"\bbetween\b|\bfrom\b.*\b(?:to|until|till)\b"#) else { return [] }
            return dates[0] < start
                ? ["From \(written(dates[0])) to today is \(length(from: dates[0], to: start))"]
                : ["From today to \(written(dates[0])) is \(length(from: start, to: dates[0]))"]
        }
        guard dates.count == 1 else { return [] }
        if let match = apart.matches(in: text).first, text.range(of: #"\b(?:what|which|when)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            let isBefore = match[3].lowercased().hasPrefix("before")
            guard let count = Int(match[1]), named(in: text).first?.start == match.range.upperBound,
                  let date = date(isBefore ? -count : count, match[2], from: dates[0]) else { return [] }
            return ["\(count) \(match[2].lowercased()) \(isBefore ? "before" : "after") \(written(dates[0])) is \(written(date))"]
        }
        guard text.range(of: weekday, options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        return ["That day is a \(written(dates[0]))"]
    }

    private static let workingDays = Finder(#"\b(?:work(?:ing)? ?days?|business days?|week ?days?|arbeitstag\p{L}*|werktag\p{L}*|работни\p{L}* дн\p{L}+|рабочи\p{L}* дн\p{L}+|робочи\p{L}* дн\p{L}+|jours? ouvr\p{L}+|"#
        + #"dias? (?:laborables?|habiles?|uteis)|giorni lavorativi|werkdagen|dni robocz\p{L}+|pracovni\p{L}* dn\p{L}+|radni\p{L}* dan\p{L}*)\b"#)

    /// "90 days after" a date.
    private static let apart = Finder(#"\b(\d{1,5}) (days?|weeks?|months?|years?) (after|from|before) (?:the )?"#)

    /// Whether a question with one date counts from today to it, or back.
    private static func isFromToday(_ text: String, other: String) -> Bool {
        text.range(of: other, options: [.regularExpression, .caseInsensitive]) == nil
            || text.range(of: #"(?<!\p{L})(?:now|today|днес|сега|heute|jetzt|aujourd|maintenant|hoy|ahora|oggi|adesso|hoje|agora|vandaag|nu|dzis|dzisiaj|teraz|dnes|сегодня|сейчас|сьогодні|зараз|danas|bugun|azi|idag|i dag)(?!\p{L})"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Only a question about days is answered: a date alone is no question.
    private static let question = #"\b(how (many|long)|days?|weeks?|weekdays?|months?|date|\w+day)\b"#

    private static let weekday = #"\b(what|which) (week)?day\b|\bday of the week\b|\ba (mon|tues|wednes|thurs|fri|satur|sun)day\b"#

    private static func asksHowLong(_ text: String) -> Bool {
        text.range(of: #"\bhow (many (days|weeks|months)|long)\b.*\b(until|till|to|since|between|from|before|away|left|ago)\b|\b(days|weeks) (until|till|since|between|left)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - In other languages

    private static func any(_ words: String) -> String {
        "(?:" + words.components(separatedBy: "|").map(MonthNames.folded).joined(separator: "|") + ")"
    }

    private static let manyDays = Finder(
        #"(?<!\p{L})"# + any("колко|сколько|скільки|колико|wie viele?|combien de|combien y a-t-il de|cuántos|cuántas|quanti|quante|quantos|quantas|hoeveel|hvor mange|hur många|ile|kolik|koliko|câte|câți|cate|hány|kaç|πόσες|kuinka monta|montako")
            + #"\s(?:\p{L}+\s)?"#
            + any("дни|дена|дней|дня|днів|дана|tagen?|jours?|días|giorni|dias|dagen|dage|dager|dagar|dni|dní|dana|zile|nap|gün|ημέρες|μέρες|päivää|седмици|недель|тижнів|wochen|semaines|semanas|settimane|weken|uger|uker|veckor|tygodni|týdnů|săptămâni|hafta")
            + #"(?!\p{L})"#
    )
    private static let untilWord = Finder(#"(?<!\p{L})"# + any("до|bis|jusqu|avant|hasta|falta|faltan|faltam|para|fino|mancano|al|até|tot|til|till|do|zbývá|până|kadar|μέχρι|έως|asti") + #"(?!\p{L})"#)
    private static let sinceWord = Finder(#"(?<!\p{L})"# + any("от|откакто|с|со|від|з|seit|depuis|desde|dal|dall|sinds|siden|sedan|od|din|από") + #"(?!\p{L})"#)
    private static let whatDay = Finder(
        #"(?<!\p{L})(?:"# + any("какъв|кой|какой|який|який|welcher|welchen|was für ein|quel|qué|que|che|welke|hvilken|vilken|jaki|który|jaký|ce|hangi")
            + #"\s"# + any("ден|день|wochentag|tag|jour|día|dia|giorno|dag|ugedag|ukedag|veckodag|dzień|den|zi|gün")
            + "|" + any("в кой ден|on welchem tag|an welchem tag|auf welchen tag|op welke dag") + #")(?!\p{L})"#
    )
    /// "след 90 дни", "in 90 Tagen", "dans 90 jours"
    private static let after = Finder(
        #"(?<!\p{L})"# + any("след|через|in|dans|dentro de|en|tra|fra|daqui a|over|om|za|peste") + #"\s(\d{1,5})\s("#
            + any("дни|дена|дней|дня|днів|tagen?|jours?|días|dias|giorni|dagen|dage|dager|dagar|dni|dní|zile") + "|"
            + any("седмици|седмица|недель|недели|тижнів|wochen?|semaines?|semanas?|settimane|weken|uger|uker|veckor|tygodni|týdnů|săptămâni") + #")(?!\p{L})"#
    )
    private static let whatDate = Finder(#"(?<!\p{L})"# + any("дата|число|datum|quelle date|fecha|che data|que data|hvilken dato|jaka data|ce dată") + #"(?!\p{L})"#)
    private static let dayAndMonth = Finder(#"(?<![\d.,])(\d{1,2})(?:\.|º|er|[- ]?(?:ти|ви|ри|ми))?\s(?:de\s|di\s)?(\p{L}{3,})(?:,?\s(?:de\s|del\s)?(\d{4}))?(?!\d)"#)
    private static let dotted = Finder(#"(?<![\d.,])(\d{1,2})\.(\d{1,2})\.(\d{4})(?!\d)"#)
    private static let feasts = [
        (Finder(#"(?<!\p{L})"# + any("коледа|noël|navidad|natale") + #"(?!\p{L})"#), 12, 25),
        (Finder(#"(?<!\p{L})"# + any("нова година|нового года|новый год|нового року|neujahr|nouvel an|año nuevo|capodanno|ano novo|nowego roku|nového roku") + #"(?!\p{L})"#), 1, 1),
    ]

    /// "Колко дни има до 5 юни?", "Was für ein Tag ist der 14. März 2027?"
    /// Both used to get nothing: only English was read. `text` is folded.
    private static func resultsElsewhere(in text: String, today: Date) -> [String] {
        if !(whatDay.matches(in: text) + whatDate.matches(in: text)).isEmpty, let match = after.matches(in: text).first, let count = Int(match[1]) {
            let isWeeks = Finder("^" + any("сед|нед|тиж|wo|sem|set|we|ug|uk|ve|ty|sa")).matches(in: match[2]).isEmpty == false
            guard let date = calendar.date(byAdding: .day, value: isWeeks ? count * 7 : count, to: today) else { return [] }
            return ["\(count) \(isWeeks ? "week" : "day")\(count == 1 ? "" : "s") from today is \(written(date))"]
        }
        let asksHowLong = !manyDays.matches(in: text).isEmpty
        guard asksHowLong || !whatDay.matches(in: text).isEmpty else { return [] }
        let isUntil = !untilWord.matches(in: text).isEmpty, isSince = !sinceWord.matches(in: text).isEmpty

        guard !asksHowLong || workingDays.matches(in: text).isEmpty else { return [] }
        let (dates, isSpan) = resolved(namedElsewhere(in: text), in: text, today: today, looksBack: asksHowLong && isSince && !isUntil)
        guard asksHowLong else { return dates.count == 1 ? ["That day is a \(written(dates[0]))"] : [] }
        if isSpan, dates.count == 2 { return ["From \(written(dates[0])) to \(written(dates[1])) is \(length(from: dates[0], to: dates[1]))"] }
        guard isUntil || isSince, dates.count == 1, !(isUntil && isSince) || isFromToday(text, other: "") else { return [] }
        return dates[0] < today ? ["From \(written(dates[0])) to today is \(length(from: dates[0], to: today))"]
            : ["From today to \(written(dates[0])) is \(length(from: today, to: dates[0]))"]
    }

    private static func namedElsewhere(in text: String) -> [Named] {
        var found: [Named] = []
        for match in dayAndMonth.matches(in: text) {
            guard let day = Int(match[1]), let month = MonthNames.elsewhere[match[2]] else { continue }
            found.append(Named(match, Int(match[3]), month, day))
        }
        for match in dotted.matches(in: text) {
            guard let day = Int(match[1]), let month = Int(match[2]) else { continue }
            found.append(Named(match, Int(match[3]), month, day))
        }
        for (feast, month, day) in feasts {
            if let match = feast.matches(in: text).first { found.append(Named(match, nil, month, day)) }
        }
        return found.sorted { $0.start < $1.start }
    }

    /// The next such day, or the last one. 29 February comes around every
    /// four years, or eight.
    private static func nearest(_ month: Int, _ day: Int, to today: Date, looksBack: Bool) -> Date? {
        let this = calendar.component(.year, from: today)
        let years = looksBack ? Array((this - 8...this).reversed()) : Array(this...this + 8)
        return years.lazy.compactMap { date($0, month, day) }.first { looksBack ? $0 <= today : $0 >= today }
    }

    // MARK: - Finding dates

    /// The days a question names, "14 January", "5 юни" or "3.5.2027", as
    /// noons in Greenwich.
    static func days(namedIn text: String, today: Date, timeZone: TimeZone, looksBack: Bool) -> [Date] {
        guard text.count <= 2_000, text.contains(where: \.isNumber) || !feastNames.matches(in: text).isEmpty else { return [] }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = timeZone
        let now = here.dateComponents([.year, .month, .day], from: today)
        guard let start = date(now.year ?? 0, now.month ?? 0, now.day ?? 0) else { return [] }
        let found = resolved(named(in: text), in: text, today: start, looksBack: looksBack).dates
        guard found.isEmpty else { return found }
        let folded = MonthNames.folded(text)
        return resolved(namedElsewhere(in: folded), in: folded, today: start, looksBack: looksBack).dates
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month =
        #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"#

    private static let iso = Finder(#"(?<![\d-])(\d{4})-(\d{2})-(\d{2})(?![\d-])"#)
    private static let dayFirst = Finder(#"(?<!\d)(\d{1,2})(?:st|nd|rd|th)?(?: of)? \#(month)(?:,? (\d{4}))?(?![\w])"#)
    private static let monthFirst = Finder(#"(?<![\w])\#(month) (\d{1,2})(?:st|nd|rd|th)?(?:,? (\d{4}))?(?![\w])"#)
    private static let feastNames = Finder(#"\b(christmas eve|christmas(?: day)?|new year['’]?s eve|new year(?:['’]?s)?(?: day)?|hallowe['’]?en|valentine['’]?s(?: day)?)\b"#)

    /// A day as a text has it, and where.
    private struct Named {
        var start: Int
        var end: Int
        var year: Int?
        var month: Int
        var day: Int

        init(_ match: Finder.Match, _ year: Int?, _ month: Int, _ day: Int) {
            (start, end) = (match.range.location, match.range.upperBound)
            (self.year, self.month, self.day) = (year, month, day)
        }
    }

    /// The dates a text names, in its order. 3/4/2027 is left out: it's March
    /// or April depending on who writes.
    private static func named(in text: String) -> [Named] {
        var found: [Named] = []
        func add(_ match: Finder.Match, _ year: Int?, _ month: Int, _ day: Int) {
            guard !found.contains(where: { $0.start == match.place }) else { return }
            found.append(Named(match, year, month, day))
        }
        for match in iso.matches(in: text) {
            guard let year = Int(match[1]), let month = Int(match[2]), let day = Int(match[3]) else { continue }
            add(match, year, month, day)
        }
        let written = dayFirst.matches(in: text)
        for match in written {
            guard let day = Int(match[1]), let month = number(ofMonth: match[2]) else { continue }
            add(match, Int(match[3]), month, day)
        }
        for match in monthFirst.matches(in: text) {
            // "5 June 2027" also has a "June 20".
            guard !written.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }),
                  let day = Int(match[2]), let month = number(ofMonth: match[1]) else { continue }
            add(match, Int(match[3]), month, day)
        }
        for match in feastNames.matches(in: text) {
            let name = match[1].lowercased()
            let day = name.hasPrefix("christmas") ? (12, name.hasSuffix("eve") ? 24 : 25)
                : name.hasPrefix("new") ? (name.hasSuffix("eve") ? (12, 31) : (1, 1))
                : name.hasPrefix("hallow") ? (10, 31) : (2, 14)
            add(match, nil, day.0, day.1)
        }
        return found.sorted { $0.start < $1.start }
    }

    // MARK: - From one to another

    private static let joining = "(to|until|till|through|thru|up to|bis|до|по|jusqu['’ ]?(?:a|au|en)|au|a|al|ao|hasta|fino a|fino al|ate|tot|do|til|till|-|–|—)"
    private static let andJoining = "(and|und|et|y|e|en|и|i|та|og|och|a)"
    private static let article = #"(?:\s?(?:the|zum|den|dem|der|le|el|il|al|o|de|\p{L}+(?:day|tag|dag)),?)?"#
    private static let isJoined = Finder(#"^\s*,?\s*\#(joining)\#(article)\s*$"#)
    private static let isJoinedByAnd = Finder(#"^\s*\#(andJoining)\#(article)\s*$"#)
    private static let isJoinedBack = Finder(#"^\s*(?:from|since|after|ab|seit|от|откакто|desde|depuis|dal)\#(article)\s*$"#)
    private static let between = Finder(#"(?<!\p{L})(?:between|zwischen|entre|между|między|tra|fra|tussen|mellem|mellom|mellan|mezi|između|intre)(?!\p{L})"#)
    /// "From 5" and "between 1 and", before "15 March".
    private static let dayBefore = Finder(#"(?<![\d.,:/-])(\d{1,2})(?:st|nd|rd|th|er|\.)?\s?(?:\#(joining)|\#(andJoining))\#(article)\s*$"#)
    /// "To 20", after "June 5".
    private static let dayAfter = Finder(#"^\s?(?:\#(joining)|\#(andJoining))(?:\s?the)?\s?(\d{1,2})(?:st|nd|rd|th)?(?=\s*(?:[?.!,)]|$))"#)

    /// The days with their years, and whether two of them are the ends of
    /// something. Each was the next there is, so that from 1 January to 31
    /// December was a day, asked in the last week of the year.
    private static func resolved(_ named: [Named], in text: String, today: Date, looksBack: Bool) -> (dates: [Date], isSpan: Bool) {
        var named = named
        let whole = text as NSString
        let isBetween = !between.matches(in: text).isEmpty
        var isSpan = false
        if named.count == 1 {
            // "Between 1 and 15 March" was from today to the 15th.
            if let match = dayBefore.matches(in: whole.substring(to: named[0].start)).first, let day = Int(match[1]), (1...31).contains(day) {
                isSpan = !match[2].isEmpty || isBetween
                named.insert(named[0], at: 0)
                named[0].day = day
            } else if let match = dayAfter.matches(in: whole.substring(from: named[0].end)).first, let day = Int(match[3]), (1...31).contains(day) {
                isSpan = !match[1].isEmpty || isBetween
                named.append(named[0])
                named[1].day = day
            }
        } else if named.count == 2, named[0].end <= named[1].start {
            let joint = whole.substring(with: NSRange(location: named[0].end, length: named[1].start - named[0].end))
            if !isJoined.matches(in: joint).isEmpty || (isBetween && !isJoinedByAnd.matches(in: joint).isEmpty) {
                isSpan = true
            } else if !isJoinedBack.matches(in: joint).isEmpty {
                // "To Christmas from 5 November"
                isSpan = true
                named.swapAt(0, 1)
            }
        }
        func date(_ named: Named) -> Date? {
            named.year.map { self.date($0, named.month, named.day) } ?? nearest(named.month, named.day, to: today, looksBack: looksBack)
        }
        guard isSpan else { return (named.compactMap(date), false) }
        let first, second: Date?
        if named[0].year == nil, named[1].year != nil {
            second = date(named[1])
            first = second.flatMap { nearest(named[0].month, named[0].day, to: $0, looksBack: true) }
        } else {
            // The one that's still going on, or the next.
            let this = calendar.component(.year, from: today)
            let current = named[0].year != nil || named[1].year != nil || looksBack ? nil : (this - 1...this + 8).lazy
                .compactMap { self.date($0, named[0].month, named[0].day) }
                .first { nearest(named[1].month, named[1].day, to: $0, looksBack: false).map { $0 >= today } ?? false }
            first = current ?? date(named[0])
            second = named[1].year != nil ? date(named[1]) : first.flatMap { nearest(named[1].month, named[1].day, to: $0, looksBack: false) }
        }
        guard let first, let second else { return ([], false) }
        return (first <= second ? [first, second] : [second, first], true)
    }

    private static let shift = Finder(
        #"\b(?:in|(?:what(?:'?s| is| was| will be)? the date|what (?:day|date)(?: is| was| will it be)?|the date)(?: be| is| was)?) (\d{1,5}) (days?|weeks?|months?|years?)( from (?:now|today)| ago)?(?=\s*(?:[?.!]|$))"#
    )

    /// "What's the date in 90 days?", "what day was 100 days ago?"
    private static func moved(in text: String, from today: Date) -> String? {
        guard text.range(of: #"\bwhat\b.*\b(date|day)\b"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let match = shift.matches(in: text).first, let count = Int(match[1]) else { return nil }
        let back = match[3].lowercased().hasSuffix("ago")
        guard let date = date(back ? -count : count, match[2], from: today) else { return nil }
        return "\(count) \(match[2].lowercased()) \(back ? "before" : "from") today is \(written(date))"
    }

    /// So many "days", "weeks", "months" or "years" from a day.
    private static func date(_ count: Int, _ unit: String, from day: Date) -> Date? {
        switch unit.lowercased().prefix(1) {
        case "d": return calendar.date(byAdding: .day, value: count, to: day)
        case "w": return calendar.date(byAdding: .day, value: count * 7, to: day)
        case "m": return calendar.date(byAdding: .month, value: count, to: day)
        default: return calendar.date(byAdding: .year, value: count, to: day)
        }
    }

    // MARK: - Dates

    private static func number(ofMonth name: String) -> Int? {
        months.firstIndex(of: String(name.lowercased().prefix(3))).map { $0 + 1 }
    }

    /// Noon on that day; nil for one that doesn't exist, like 31 June.
    private static func date(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        guard (1583...9999).contains(year), let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day ? date : nil
    }

    private static func length(from first: Date, to second: Date) -> String {
        let days = calendar.dateComponents([.day], from: first, to: second).day ?? 0
        func said(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s")" }
        guard abs(days) >= 14 else { return said(days, "day") }
        let weeks = said(abs(days) / 7, "week") + (days % 7 == 0 ? "" : " and " + said(abs(days) % 7, "day"))
        let parts = calendar.dateComponents([.year, .month, .day], from: min(first, second), to: max(first, second))
        let calendarly = [(parts.year ?? 0, "year"), (parts.month ?? 0, "month"), (parts.day ?? 0, "day")]
            .filter { $0.0 > 0 }.map { said($0.0, $0.1) }.joined(separator: ", ")
        return "\(said(days, "day")), which is \(weeks)" + (abs(days) >= 60 ? ", or \(calendarly)" : "")
    }

    private static func written(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE, d MMMM yyyy"
        return formatter.string(from: date)
    }

    /// A pattern, upper or lower case, with its groups as text.
    private struct Finder: @unchecked Sendable {
        struct Match {
            let range: NSRange
            let groups: [String]
            var place: Int { range.location }
            subscript(index: Int) -> String { groups[index] }
        }

        private let pattern: NSRegularExpression?

        init(_ pattern: String) {
            self.pattern = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }

        func matches(in text: String) -> [Match] {
            (pattern?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).map { match in
                Match(range: match.range, groups: (0..<match.numberOfRanges).map { index in
                    Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
                })
            }
        }
    }
}
