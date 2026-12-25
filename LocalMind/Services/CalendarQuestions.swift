//
//  CalendarQuestions.swift
//  LocalMind
//
//  "What do I have next week?" and "When is my next dentist appointment?",
//  asked of a calendar. No word of the first is in the calendar, so its
//  events weren't found, and a choir that sings every Tuesday is in the file
//  once, on the day it began. The days asked about are looked up here.
//

import Foundation

nonisolated enum CalendarQuestions {
    /// What a question asks of the calendars among some texts, a line for
    /// each. `attached` where the texts are files in the chat itself, which a
    /// question that names a day is then about. `earlier` are the questions
    /// before it, for "And on Friday?"
    static func results(
        for question: String, after earlier: [String] = [], in texts: [String], attached: Bool = false,
        today: Date = Date(), timeZone: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday
    ) -> [String] {
        let texts = texts.filter(hasCalendar)
        guard !texts.isEmpty, let asked = asked(question, after: earlier.suffix(4), attached: attached, today: today, timeZone: timeZone, firstWeekday: firstWeekday) else { return [] }
        let now = Day(today, in: timeZone)
        let calendars = texts.prefix(6).map(calendar(in:)).filter { !$0.events.isEmpty }
        var found: [String] = []
        var empty: [String] = []
        for calendar in calendars {
            let name = calendar.name.isEmpty ? "the calendar" : "the calendar \(calendar.name)"
            let events = named(by: asked.terms, in: calendar.events)
            if asked.periods.isEmpty {
                if events.isEmpty {
                    guard asked.terms.isEmpty, asked.isAhead else { continue }
                    let next = occurrences(of: calendar.events, from: now, to: now + furthest).prefix(5)
                    if !next.isEmpty { found.append("Next in \(name): " + next.map(\.said).joined(separator: "; ")) }
                    continue
                }
                let ahead = occurrences(of: events, from: now, to: now + furthest)
                let past = occurrences(of: events, from: now - furthest, to: now - 1)
                var parts = ahead.prefix(4).map(\.said)
                if ahead.isEmpty { parts.append("none from today on") }
                if let last = past.last { parts.append("the last before today was " + last.said) }
                if !(ahead.isEmpty && past.isEmpty) {
                    found.append("In \(name), about “\(asked.terms.map(\.written).joined(separator: " "))”: " + parts.joined(separator: "; "))
                }
                continue
            }
            for period in asked.periods {
                // "When is yoga next week?" is about yoga, if there is any.
                var days = occurrences(of: events, from: period.first, to: period.last)
                if days.isEmpty {
                    guard asked.isAboutPlans else { continue }
                    days = occurrences(of: calendar.events, from: period.first, to: period.last)
                }
                if days.isEmpty {
                    // "What events happened in 1948?" isn't about anyone's own.
                    guard attached || period.last.number - period.first.number < 100 else { continue }
                    empty.append("Nothing in \(name) \(period.name)")
                } else {
                    let rest = days.count - mostInPeriod
                    found.append("In \(name), \(period.name): " + days.prefix(mostInPeriod).map(\.said).joined(separator: "; ") + (rest > 0 ? "; and \(rest) more" : ""))
                }
            }
        }
        return Array((found + empty).prefix(6))
    }

    /// Whether a question is one for a calendar, before all of the Mac's is
    /// read for it.
    static func isAsking(_ question: String, after earlier: [String] = [], today: Date = Date()) -> Bool {
        asked(question, after: earlier.suffix(4), attached: false, today: today, timeZone: .current, firstWeekday: Calendar.current.firstWeekday) != nil
    }

    /// The documents with a calendar that has something to say to a question.
    /// `context` is what was said before it, a line each, and the question.
    static func documents(with question: String, context: String? = nil, in chunks: [KnowledgeChunk], today: Date = Date()) -> [UUID] {
        let before = (context ?? "").components(separatedBy: "\n").last {
            $0 != question && asked($0, after: [], attached: false, today: today, timeZone: .current, firstWeekday: Calendar.current.firstWeekday)?.isAboutPlans == true
        }
        let earlier = before.map { [$0] } ?? []
        guard asked(question, after: earlier[...], attached: false, today: today, timeZone: .current, firstWeekday: Calendar.current.firstWeekday) != nil else { return [] }
        // Only a calendar's first passage says that it is one.
        var order: [UUID] = []
        for chunk in chunks where hasCalendar(chunk.text) && !order.contains(chunk.documentID) { order.append(chunk.documentID) }
        guard !order.isEmpty else { return [] }
        return order.filter { id in
            let text = KnowledgeBaseStore.stitch(chunks.filter { $0.documentID == id }.map(\.text))
            return !results(for: question, after: earlier, in: [text], today: today).isEmpty
        }
    }

    static func hasCalendar(_ text: String) -> Bool { text.contains(CalendarAndContactsText.opening) }

    /// How far ahead and back "my next appointment" is looked for.
    private static let furthest = 800
    private static let mostInPeriod = 25

    // MARK: - What's asked

    private struct Asked {
        var terms: [TableQuestions.Term]
        var periods: [Period]
        /// About one's own days, "What do I have on Friday?", and not just
        /// about something with a day in it.
        var isAboutPlans: Bool
        var isAhead: Bool
    }

    struct Period: Equatable {
        let name: String
        let first: Day
        let last: Day
    }

    private static func asked(_ question: String, after earlier: ArraySlice<String>, attached: Bool, today: Date, timeZone: TimeZone, firstWeekday: Int) -> Asked? {
        guard question.count <= 300 else { return nil }
        // "Write a news report about the event" has one of the words too.
        let isAboutPlans = matches(own, question)
            || (matches(nouns, question) && question.count <= 160 && (question.contains("?") || matches(#"^\W*(?:any|show|list|what|which|when|my|tell)\b"#, question)))
        let periods = periods(in: question, today: today, timeZone: timeZone, firstWeekday: firstWeekday)
        let terms = TableQuestions.terms(of: question).filter { !common.contains($0.stem) }
        // "How much did I spend last month?" isn't about the calendar.
        let isForFigures = TableQuestions.asksForFigures(question) && !matches(nouns, question)
        if !isForFigures, isAboutPlans || (attached && !periods.isEmpty) || (matches(whens, question) && !terms.isEmpty) {
            return Asked(terms: terms, periods: periods, isAboutPlans: isAboutPlans || attached, isAhead: matches(aheads, question) || attached)
        }
        // "And on Friday?"
        guard !isForFigures, !periods.isEmpty, question.split(whereSeparator: \.isWhitespace).count <= 6, let previous = earlier.last,
              let before = asked(previous, after: earlier.dropLast(), attached: attached, today: today, timeZone: timeZone, firstWeekday: firstWeekday), before.isAboutPlans || attached else { return nil }
        return Asked(terms: terms.isEmpty ? before.terms : terms, periods: periods, isAboutPlans: true, isAhead: true)
    }

    /// `looksBack` where a day named is one that was; otherwise the question
    /// tells.
    static func periods(in question: String, today: Date, timeZone: TimeZone, firstWeekday: Int, looksBack: Bool = false) -> [Period] {
        // 3/4/2027 is in March or in April, and not all of 2027.
        let (question, isUnsure) = AskedTime.withDaysInOrder(question)
        guard !isUnsure else { return [] }
        let looksBack = looksBack || matches(backs, question)
        let found = named(in: question, today: today, timeZone: timeZone, firstWeekday: firstWeekday, looksBack: looksBack)
        // "What did Ana write since Monday?" was about Monday alone.
        guard found.periods.count == 1, !found.isSpan, let period = found.periods.first else { return found.periods }
        let now = Day(today, in: timeZone)
        func said(from first: Day, to last: Day, _ name: String) -> [Period] {
            first <= last ? [Period(name: name, first: first, last: last)] : found.periods
        }
        if matches(sinceDay, question) { return said(from: period.first, to: now, "since \(period.first.said)") }
        if matches(untilDay, question) {
            return said(from: looksBack ? Day(1970, 1, 1) : now, to: period.last, "until \(period.last.said)")
        }
        if matches(beforeDay, question) {
            return said(from: looksBack ? Day(1970, 1, 1) : now, to: period.first - 1, "before \(period.first.said)")
        }
        if matches(afterDay, question) {
            return looksBack ? said(from: period.last + 1, to: now, "after \(period.last.said)")
                : said(from: period.last + 1, to: period.last + 30, "in the 30 days after \(period.last.said)")
        }
        return found.periods
    }

    /// Some words right before a day or another time.
    private static func right(before words: String) -> String {
        let months = Day.months.map { $0.lowercased() } + MonthNames.elsewhere.keys.sorted()
        let times = weekdays.keys.sorted() + months + [
            "today", "tomorrow", "yesterday", "week", "month", "weekend", "christmas", "new year", "easter", "вчера", "днес", "утре", "седмица", "месец", "коледа",
            "heute", "gestern", "morgen", "woche", "monat", "weihnachten", "hier", "semaine", "noël", "ayer", "mañana", "semana", "navidad",
        ]
        // "The day after tomorrow" is a day itself.
        return #"(?<!\p{L})(?<!day )(?<!week )(?:"# + words + #")\s+(?:(?:the|on|next|last|this|den|dem|der|am|le|la|el|миналата|миналия|следващата|следващия|letzter|letzte|nächster|nächste)\s+){0,2}(?:"#
            + times.joined(separator: "|") + #"|\d{4}-\d\d|\d{1,2}(?:st|nd|rd|th|\.|er)?\s+(?:of\s+|de\s+)?(?:"# + months.joined(separator: "|") + #"))(?!\p{L})"#
    }

    private static let sinceDay = right(before: "since|откакто|от|seit|depuis|desde|sinds|dal|od")
    private static let untilDay = right(before: "until|till|by|до|bis|bis zum|jusqu(?:'|’)?(?:à|au)|hasta|tot")
    private static let beforeDay = right(before: "before|преди|vor|avant|antes de|antes del|voor")
    private static let afterDay = right(before: "after|след|nach|après|después de|después del|na")
    private static let weekdaySpan: String = {
        let days = "(?:" + weekdays.keys.sorted().joined(separator: "|") + ")"
        return #"(?<!\p{L})"# + days + #"\s*(?:to|until|till|through|thru|-|–|bis|до|à|a|al|tot|do)\s*"# + days + #"(?!\p{L})|(?<!\p{L})(?:between|между|zwischen|entre)\s+\p{L}*\s?"#
            + days + #"\s+(?:and|и|und|et|y)\s+\p{L}*\s?"# + days + #"(?!\p{L})"#
    }()

    /// The periods it names by themselves, and whether it has both ends of one.
    private static func named(in question: String, today: Date, timeZone: TimeZone, firstWeekday: Int, looksBack: Bool) -> (periods: [Period], isSpan: Bool) {
        let now = Day(today, in: timeZone)
        let dates = DateSums.days(namedIn: question, today: today, timeZone: timeZone, looksBack: looksBack)
        if !dates.isEmpty {
            let days = dates.map { Day($0, in: .gmt) }
            // "From 3 to 9 May" and "between 3 May and 9 May"
            if days.count == 2, days[0] < days[1], matches(#"\b(?:from|between|until|till|to|от|между|vom|zwischen|bis|du|entre|del|desde|dal|van|tussen)\b"#, question) {
                return ([Period(name: "from \(days[0].said) to \(days[1].said)", first: days[0], last: days[1])], true)
            }
            return (days.prefix(3).map { Period(name: "on \($0.said)", first: $0, last: $0) }, false)
        }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = timeZone
        here.firstWeekday = firstWeekday
        let asked = AskedPeriod.periods(in: question, today: today, calendar: here, ahead: true, looksBack: looksBack)
        // "Friday next week" is in next week.
        let words = MonthNames.folded(question).split { !$0.isLetter }.map(String.init)
        let named = words.compactMap { weekdays[$0] }
        if !named.isEmpty {
            let week = asked.first.flatMap { Day($0.first) }.flatMap { first in asked.first.flatMap { Day($0.last) }.map { (first, $0) } }
            let days = named.prefix(3).map { weekday in
                var day = now + (weekday - now.weekday + 7) % 7
                // "Next Thursday", said on one.
                if day == now, matches(aheads, question) { day = day + 7 }
                if let week, week.1.number - week.0.number == 6 {
                    day = week.0 + (weekday - week.0.weekday + 7) % 7
                } else if looksBack {
                    day = now - ((now.weekday - weekday + 6) % 7 + 1)
                }
                return Period(name: "on \(day.said)", first: day, last: day)
            }
            // "From Monday to Friday" left out the days between.
            if days.count == 2, matches(weekdaySpan, question) {
                var first = days[0].first, last = days[1].last
                if last < first { if looksBack { first = first - 7 } else { last = last + 7 } }
                return ([Period(name: "from \(first.said) to \(last.said)", first: first, last: last)], true)
            }
            return (days, false)
        }
        // "On the 8th": the next, or the last.
        if asked.isEmpty, let match = question.range(of: dayOfMonth, options: [.regularExpression, .caseInsensitive]),
           let number = Int(question[match].filter(\.isNumber)), (1...31).contains(number) {
            let days = (0...62).lazy.map { looksBack ? now - $0 : now + $0 }
            if let day = days.first(where: { $0.parts.day == number }) { return ([Period(name: "on \(day.said)", first: day, last: day)], false) }
        }
        return (asked.compactMap { period in
            // "In January": the next one, or the last.
            if period.first.count == 3, let month = Int(period.first.dropFirst()) {
                let (year, current, _) = now.parts
                let that = looksBack ? (month <= current ? year : year - 1) : (month >= current ? year : year + 1)
                return Period(name: "\(period.name) \(that)", first: Day(that, month, 1), last: Day(that, month, Day.length(ofMonth: month, that)))
            }
            guard let first = Day(period.first), let last = Day(period.last) else { return nil }
            return Period(name: period.name, first: first, last: last)
        }, false)
    }

    private static let dayOfMonth = #"\bon the \d{1,2}(?:st|nd|rd|th)\b(?! \p{L}+ (?:page|floor))|\bam \d{1,2}\.(?=\s*(?:\p{Ll}|[?!.]|$))|(?<!\p{L})на \d{1,2}-?(?:ви|ри|ти|ми)(?!\p{L})"#

    /// The events with more than half of a question's words, of which only
    /// those with the most.
    private static func named(by terms: [TableQuestions.Term], in events: [Event]) -> [Event] {
        guard !terms.isEmpty else { return [] }
        let counts = events.map { event in
            let words = Set(TableQuestions.terms(of: event.title + " " + event.about).map(\.stem))
            return terms.filter { words.contains($0.stem) }.count
        }
        guard let most = counts.max(), most * 2 > terms.count else {
            // "Choir practice" is just called "Choir" there.
            return events.filter { event in
                let title = TableQuestions.terms(of: event.title).map(\.stem)
                return !title.isEmpty && title.allSatisfy { word in terms.contains { $0.stem == word } }
            }
        }
        return zip(events, counts).filter { $0.1 == most }.map(\.0)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let nouns = #"\b(?:calendar|schedule|agenda|appointments?|meetings?|events?|календар\p{L}*|срещ[аи]\p{L}*|събити\p{L}+|ангажимент\p{L}*|termine?n?|besprechung\p{L}*|kalender|"#
        + #"rendez-vous|rdv|réunions?|calendrier|citas?|reuni(?:ón|ones|ão|ões)|calendario|eventos?|appuntament[oi]|impegn[oi]|riunion[ei]|compromissos?|calendário|afspra(?:ak|ken)|vergadering\p{L}*|spotka\p{L}+|kalendarz\p{L}*|wydarze\p{L}+|"#
        + #"встреч\p{L}*|событи\p{L}+|зустріч\p{L}*|поді[яїй]\p{L}*)\b"#

    private static let own = #"\b(?:(?:do|did|will) (?:i|we) have\b(?! to\b)|(?:am|are|was|were) (?:i|we) (?:free|busy|doing|going)|(?:what(?:'|’)?s|what is|anything|something) (?:on|planned|happening|coming up)|"#
        + #"what (?:am|are|did|was) (?:i|we) (?:do|doing)|имам(?:е)? ли|какво имам\p{L}*|зает\p{L}* ли|свобод\p{L}+ ли|habe ich|haben wir|bin ich frei|ai-je|j(?:'|’)ai quoi|qu(?:'|’)est-ce que j(?:'|’)ai|suis-je libre|qué tengo|tengo algo|estoy libre|"#
        + #"cosa ho|che ho|sono liber[oa]|o que (?:eu )?tenho|tenho algo|estou livre|heb ik|ben ik vrij|co mam|czy mam|что у меня|есть ли у меня|свобод\p{L}+ ли|що (?:в|у) мене)\b"#

    private static let whens = #"\b(?:when|what (?:day|time|date)|кога|кой ден|колко часа|wann|quand|quelle heure|cuándo|qué día|a qué hora|quando|che ora|que horas|wanneer|hoe laat|kiedy|o której|когда|во сколько|коли|når|när|kdy|când)\b"#

    private static let aheads = #"\b(?:next|upcoming|coming up|soon|следващ\p{L}+|предсто\p{L}+|nächste\p{L}?|prochaine?s?|próxim[oa]s?|prossim[oaie]|volgende|następn\p{L}+|следующ\p{L}+|наступн\p{L}+)\b"#

    private static let backs = #"\b(?:last|did|was|were|had|ago|беше|бяха|имах|letzte\p{L}?|war|hatte|dernière?|était|avais|pasad[oa]|tuve|fue|scors[oa]|avevo|passad[oa]|tive|vorige|afgelopen|had|ostatni\p{L}*|był\p{L}*|прошл\p{L}+|был\p{L}*|минул\p{L}+|бу[вл]\p{L}*)\b"#

    /// Words that say when or that it's a plan, not which.
    private static let common: Set<String> = Set(TableQuestions.terms(of: """
        calendar schedule agenda appointment meeting event next upcoming coming soon anything something nothing planned plan happening free busy going doing week weekend tomorrow tonight \
        morning afternoon evening monday tuesday wednesday thursday friday saturday sunday again start begin end due before after until since date
        кога какво имам имаме ден седмица месец следващата следващия утре днес събота неделя понеделник вторник сряда четвъртък петък среща събитие календар календара моята моят имаш
        wann ist mein meine nächste nächster nächsten termin habe ich der die das woche monat morgen heute kalender hat den montag dienstag mittwoch donnerstag freitag samstag sonntag was für
        quand est prochain prochaine mon semaine mois demain aujourd hui rendez vous dans les lundi mardi mercredi jeudi vendredi samedi dimanche avec
        cuándo cuando próximo próxima cita tengo que mañana hoy semana mes lunes martes miércoles jueves viernes sábado domingo con para
        quando prossimo prossima appuntamento cosa domani oggi settimana mese lunedì martedì mercoledì giovedì venerdì sabato domenica che è il mio mia meu minha é o a amanhã hoje
        wanneer volgende afspraak mijn heb morgen vandaag maand maandag dinsdag woensdag donderdag vrijdag zaterdag zondag het een
        kiedy następne następny spotkanie mam jutro dzisiaj tydzień tygodniu miesiąc moje mój
        когда следующая следующий встреча меня мой моя завтра сегодня неделе неделю неделя месяц понедельник вторник среда среду четверг пятница пятницу суббота воскресенье что
        """).map(\.stem))

    /// 0 for Monday.
    private static let weekdays: [String: Int] = {
        let days = [
            "monday|mon|понеделник|montag|lundi|lunes|lunedi|segunda|maandag|poniedzialek|понедельник|понедiлок|mandag|mandag",
            "tuesday|tue|вторник|dienstag|mardi|martes|martedi|terca|dinsdag|wtorek|вівторок|tirsdag|tisdag",
            "wednesday|wed|сряда|mittwoch|mercredi|miercoles|mercoledi|quarta|woensdag|sroda|srode|среда|среду|середа|середу|onsdag",
            "thursday|thu|четвъртък|donnerstag|jeudi|jueves|giovedi|quinta|donderdag|czwartek|четверг|четвер|torsdag",
            "friday|fri|петък|freitag|vendredi|viernes|venerdi|sexta|vrijdag|piatek|пятница|пятницу|пʼятниця|fredag",
            "saturday|събота|samstag|sonnabend|samedi|sabado|sabato|zaterdag|sobota|sobote|суббота|субботу|субота|суботу|lordag|lördag",
            "sunday|неделя|sonntag|dimanche|domingo|domenica|zondag|niedziela|niedziele|воскресенье|неділя|неділю|sondag|söndag",
        ]
        return Dictionary(days.enumerated().flatMap { day in day.element.split(separator: "|").map { (MonthNames.folded(String($0)), day.offset) } }) { first, _ in first }
    }()

    // MARK: - Events

    /// An event of a calendar as `CalendarAndContactsText` wrote it.
    struct Event {
        var title: String
        /// Where, with whom and what about.
        var about = ""
        var place = ""
        var first: Day
        var last: Day
        /// "10:00 to 10:45", "" for a whole day.
        var time: String
        var rule: Rule?
    }

    struct Rule {
        enum Unit: String { case day, week, month, year }
        var unit: Unit
        var step = 1
        /// Weekdays, 0 for Monday, and which of the month's: -1 is its last.
        var weekdays: [(place: Int?, day: Int)] = []
        /// Days of the month, -1 for the last.
        var days: [Int] = []
        var count: Int?
        var until: Day?
        var skipped: Set<Day> = []
    }

    private struct Occurrence {
        let event: Event
        let day: Day

        /// "Thursday, 14 January 2027, 10:00 to 10:45: Dentist (Vitosha 10)"
        var said: String {
            let length = event.last.number - event.first.number
            // Past midnight is still one evening.
            let days = length > 0 && event.time.isEmpty ? " to \((day + length).said)" : ""
            return day.said + days + (event.time.isEmpty ? "" : ", \(event.time)") + ": " + event.title
                + (event.place.isEmpty ? "" : " (\(event.place.prefix(80)))")
        }
    }

    static func calendar(in text: String) -> (name: String, events: [Event]) {
        var name = ""
        var events: [Event] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix(CalendarAndContactsText.opening) {
                name = String(line.dropFirst(CalendarAndContactsText.opening.count)).trimmingCharacters(in: .whitespaces)
            } else if let event = event(from: line) {
                events.append(event)
            } else if let last = events.indices.last {
                if line.isEmpty { continue }
                if line.hasPrefix("Repeats "), events[last].rule == nil {
                    events[last].rule = rule(from: String(line.dropFirst(8)))
                } else if line.hasPrefix("Place: ") {
                    events[last].place = String(line.dropFirst(7))
                    events[last].about += " " + events[last].place
                } else if line.hasPrefix("With: ") {
                    events[last].about += " " + line.dropFirst(6)
                }
            }
        }
        return (name, events)
    }

    private static let written = try? NSRegularExpression(pattern:
        #"^(To do: )?(?:(.*), due )?\p{L}+day, (\d{1,2} \p{L}+ \d{4})(?:, (\d\d:\d\d))?(?: to (?:\p{L}+day, (\d{1,2} \p{L}+ \d{4}))?(?:, )?(\d\d:\d\d)?)?( \(all day\))?(?:: (.*))?$"#
    )

    private static func event(from line: String) -> Event? {
        guard line.contains("day, "), let match = written?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func group(_ index: Int) -> String? { Range(match.range(at: index), in: line).map { String(line[$0]) } }
        let isToDo = group(1) != nil
        guard let first = group(3).flatMap(Day.init(written:)), let title = isToDo ? group(2).map({ "to do, " + $0 }) : group(8), isToDo == (group(2) != nil) else { return nil }
        let start = group(4) ?? "", end = group(6) ?? ""
        return Event(
            title: title, first: first, last: max(first, group(5).flatMap(Day.init(written:)) ?? first),
            time: start.isEmpty || end.isEmpty ? start : "\(start) to \(end)"
        )
    }

    /// "every 2 weeks on Tuesday and Thursday until Wednesday, 30 June 2027"
    static func rule(from text: String) -> Rule? {
        guard text.hasPrefix("every "), !text.contains("=") else { return nil }
        let parts = text.components(separatedBy: ", but not on ")
        let days = parts[0].components(separatedBy: " until ")
        let pieces = days[0].components(separatedBy: ", ").filter { !$0.hasSuffix("times in all") }.joined(separator: ", ").components(separatedBy: " on ")
        let words = pieces[0].split(separator: " ").dropFirst()
        guard let last = words.last, let unit = Rule.Unit(rawValue: last.hasSuffix("s") ? String(last.dropLast()) : String(last)) else { return nil }
        var rule = Rule(unit: unit, step: max(1, words.first.flatMap { Int($0) } ?? 1))
        if pieces.count > 1 {
            if pieces[1].hasPrefix("day ") {
                rule.days = pieces[1].dropFirst(4).components(separatedBy: ", ").compactMap { $0 == "last" ? -1 : Int($0) }
            } else {
                rule.weekdays = pieces[1].replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ").compactMap { day in
                    let words = day.split(separator: " ")
                    guard let name = words.last, let weekday = weekdays[name.lowercased()] else { return nil }
                    guard words.count > 1 else { return (nil, weekday) }
                    let place = words.dropFirst().dropLast().joined(separator: " ")
                    return CalendarAndContactsText.places.first { $0.value == place }.flatMap { Int($0.key) }.map { ($0, weekday) }
                }
            }
            guard !rule.days.isEmpty || !rule.weekdays.isEmpty else { return nil }
        }
        if let count = days[0].range(of: #"\d+(?= times in all)"#, options: .regularExpression) { rule.count = Int(days[0][count]) }
        if days.count > 1 {
            guard let until = Day(written: String(days[1].drop { !$0.isNumber })) else { return nil }
            rule.until = until
        }
        if parts.count > 1 { rule.skipped = Set(parts[1].components(separatedBy: "; ").compactMap { Day(written: String($0.drop { !$0.isNumber })) }) }
        return rule
    }

    /// Each time some events take place, from one day to another, in order.
    private static func occurrences(of events: [Event], from: Day, to: Day) -> [Occurrence] {
        events.enumerated().flatMap { index, event in
            days(of: event, from: from, to: to).map { (day: $0, index: index, event: event) }
        }
        .sorted { ($0.day, $0.event.time, $0.index) < ($1.day, $1.event.time, $1.index) }
        .map { Occurrence(event: $0.event, day: $0.day) }
    }

    /// The days an event starts on, of those that reach into some days.
    static func days(of event: Event, from: Day, to: Day) -> [Day] {
        let length = event.last.number - event.first.number
        guard event.first <= to else { return [] }
        guard let rule = event.rule else { return event.first + length >= from ? [event.first] : [] }
        var found: [Day] = []
        var count = 0
        let (year, month, day) = event.first.parts
        let end = min(to, rule.until ?? to)
        // Ends when it's past the days asked about. Every fourth year or
        // fifth Friday comes seldom, but each turn moves on.
        for turn in 0..<40_000 {
            var starts: [Day] = []
            let beginning: Day
            switch rule.unit {
            case .day:
                beginning = event.first + turn * rule.step
                if rule.weekdays.isEmpty || rule.weekdays.contains(where: { $0.day == beginning.weekday }) { starts = [beginning] }
            case .week:
                beginning = event.first - event.first.weekday + turn * rule.step * 7
                starts = rule.weekdays.isEmpty ? [beginning + event.first.weekday] : rule.weekdays.map { beginning + $0.day }
            case .month, .year:
                let months = rule.unit == .month ? year * 12 + month - 1 + turn * rule.step : (year + turn * rule.step) * 12 + month - 1
                let (inYear, inMonth) = (months / 12, months % 12 + 1)
                beginning = Day(inYear, inMonth, 1)
                let last = Day.length(ofMonth: inMonth, inYear)
                if !rule.weekdays.isEmpty {
                    for weekday in rule.weekdays {
                        let days = (0..<last).map { beginning + $0 }.filter { $0.weekday == weekday.day }
                        guard let place = weekday.place else { starts += days; continue }
                        let index = place > 0 ? place - 1 : days.count + place
                        if days.indices.contains(index) { starts.append(days[index]) }
                    }
                } else {
                    starts = (rule.days.isEmpty ? [day] : rule.days).map { $0 < 0 ? last + 1 + $0 : $0 }.filter { $0 >= 1 && $0 <= last }.map { beginning + ($0 - 1) }
                }
            }
            guard beginning <= end else { break }
            for start in starts.sorted() where start >= event.first {
                count += 1
                guard start <= end, rule.count.map({ count <= $0 }) ?? true else { return found }
                if start + length >= from, !rule.skipped.contains(start) { found.append(start) }
            }
        }
        return found
    }
}

/// A day on the calendar, whatever the time zone: counted from 1 January 1970.
nonisolated struct Day: Hashable, Comparable {
    let number: Int

    private init(number: Int) { self.number = number }

    init(_ year: Int, _ month: Int, _ day: Int) {
        // Years from March, so that a leap day comes last.
        let shifted = month > 2 ? year : year - 1
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let ofEra = shifted - era * 400
        let ofYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        number = era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
    }

    init(_ date: Date, in timeZone: TimeZone) {
        number = Int(((date.timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: date))) / 86_400).rounded(.down))
    }

    /// "2026-11-31" is the month's last.
    init?(_ iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return nil }
        self.init(parts[0], parts[1], min(parts[2], Self.length(ofMonth: parts[1], parts[0])))
    }

    /// "14 January 2027"
    init?(written: String) {
        let parts = written.split(separator: " ")
        guard parts.count == 3, let day = Int(parts[0]), let month = Self.months.firstIndex(of: String(parts[1])), let year = Int(parts[2]) else { return nil }
        self.init(year, month + 1, day)
    }

    var parts: (year: Int, month: Int, day: Int) {
        let shifted = number + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let ofEra = shifted - era * 146_097
        let yearOfEra = (ofEra - ofEra / 1_460 + ofEra / 36_524 - ofEra / 146_096) / 365
        let ofYear = ofEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let month = (5 * ofYear + 2) / 153
        return (yearOfEra + era * 400 + (month >= 10 ? 1 : 0), month < 10 ? month + 3 : month - 9, ofYear - (153 * month + 2) / 5 + 1)
    }

    /// 0 for Monday.
    var weekday: Int { ((number + 3) % 7 + 7) % 7 }

    var said: String {
        let (year, month, day) = parts
        return "\(Self.weekdays[weekday]), \(day) \(Self.months[month - 1]) \(year)"
    }

    static func length(ofMonth month: Int, _ year: Int) -> Int {
        Day(month == 12 ? year + 1 : year, month == 12 ? 1 : month + 1, 1).number - Day(year, month, 1).number
    }

    static func < (first: Day, second: Day) -> Bool { first.number < second.number }
    static func + (day: Day, count: Int) -> Day { Day(number: day.number + count) }
    static func - (day: Day, count: Int) -> Day { Day(number: day.number - count) }

    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
}
