//
//  AskedPeriod.swift
//  LocalMind
//
//  "Last month", "this year", "the last 30 days", "in March": the time a
//  question about a spreadsheet's rows is about, as days to compare theirs to.
//

import Foundation

nonisolated struct AskedPeriod: Equatable {
    /// With its preposition, and the dates it was taken for: "in November
    /// 2026 (last month)".
    let name: String
    /// "2026-11-01" and "2026-11-30"; for a month of any year "-03" twice.
    let first: String
    let last: String

    func contains(_ day: String) -> Bool {
        guard day.count == 10 else { return false }
        return first.count == 3 ? day.dropFirst(4).hasPrefix(first) : day >= first && day <= last
    }

    /// The periods a question names, months by name before all others. Those
    /// to come, "next week", only where asked for: a bank statement has none,
    /// and "morgen" is the morning too. `looksBack` where "the weekend" is the
    /// one before, though there may be plans ahead.
    static func periods(
        in question: String, today: Date = Date(), calendar: Calendar = .current, ahead: Bool = false, looksBack: Bool = false
    ) -> [AskedPeriod] {
        let named = months(in: question)
        if !named.isEmpty { return named }
        var here = Calendar(identifier: .gregorian)
        here.timeZone = calendar.timeZone
        here.firstWeekday = calendar.firstWeekday
        let text = " " + MonthNames.folded(question).split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "

        func iso(_ date: Date) -> String {
            let day = here.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        }
        func dates(_ from: Date, _ to: Date, _ said: String) -> AskedPeriod {
            AskedPeriod(name: "from \(iso(from)) to \(iso(to)) (\(said))", first: iso(from), last: iso(to))
        }
        func year(_ year: Int, _ said: String? = nil) -> AskedPeriod {
            AskedPeriod(name: "in \(year)" + (said.map { " (\($0))" } ?? ""), first: "\(year)-01-01", last: "\(year)-12-31")
        }
        /// The whole month or week that is `back` before this one.
        func whole(_ unit: Calendar.Component, back: Int, _ said: String) -> AskedPeriod? {
            guard let then = here.date(byAdding: unit, value: -back, to: today), let span = here.dateInterval(of: unit, for: then),
                  let end = here.date(byAdding: .hour, value: -12, to: span.end) else { return nil }
            guard unit == .month else { return dates(span.start, end, said) }
            let day = here.dateComponents([.year, .month], from: then)
            return AskedPeriod(name: "in \(monthNames[(day.month ?? 1) - 1]) \(day.year ?? 0) (\(said))", first: iso(span.start), last: iso(end))
        }

        // "The last three months"
        let inDigits = " " + text.split(separator: " ").map { word in numbers[String(word)].map(String.init) ?? String(word) }.joined(separator: " ") + " "
        if let (number, word) = counted(in: inDigits, by: counts) {
            let unit: Calendar.Component = countedWeeks.contains(word) ? .weekOfYear : countedMonths.contains(word) ? .month : .day
            let said = "the last \(number) \(unit == .day ? "day" : unit == .month ? "month" : "week")\(number == 1 ? "" : "s")"
            return here.date(byAdding: unit, value: -number, to: today).map { [dates($0, today, said)] } ?? []
        }
        let this = here.component(.year, from: today)
        // From Monday, 0.
        let weekday = (here.component(.weekday, from: today) + 5) % 7
        let isLastWeekend = lastWeekend.contains { text.contains(" \($0) ") }
        if ahead {
            if let (number, word) = counted(in: inDigits, by: nextCounts) {
                let unit: Calendar.Component = countedWeeks.contains(word) ? .weekOfYear : countedMonths.contains(word) ? .month : .day
                let said = "the next \(number) \(unit == .day ? "day" : unit == .month ? "month" : "week")\(number == 1 ? "" : "s")"
                return here.date(byAdding: unit, value: number, to: today).map { [dates(today, $0, said)] } ?? []
            }
            // "What do I have in two weeks?" is about the week it is then.
            if !looksBack, let (number, word) = counted(in: inDigits, by: inCounts) {
                let said = "in \(number) "
                if countedWeeks.contains(word) { return whole(.weekOfYear, back: -number, said + (number == 1 ? "week" : "weeks")).map { [$0] } ?? [] }
                if countedMonths.contains(word) { return whole(.month, back: -number, said + (number == 1 ? "month" : "months")).map { [$0] } ?? [] }
                return here.date(byAdding: .day, value: number, to: today).map {
                    [AskedPeriod(name: "on \(iso($0)) (\(said)\(number == 1 ? "day" : "days"))", first: iso($0), last: iso($0))]
                } ?? []
            }
            for (kind, phrases) in spokenAhead where !(kind == .weekend && (looksBack || isLastWeekend)) && phrases.contains(where: { text.contains(" \($0) ") }) {
                func day(_ from: Int, _ said: String) -> AskedPeriod? {
                    here.date(byAdding: .day, value: from, to: today).map { AskedPeriod(name: "on \(iso($0)) (\(said))", first: iso($0), last: iso($0)) }
                }
                let found: AskedPeriod?
                switch kind {
                case .dayAfterTomorrow: found = day(2, "the day after tomorrow")
                case .tomorrow: found = day(1, "tomorrow")
                case .tonight: found = day(0, "today")
                case .weekAfterNext: found = whole(.weekOfYear, back: -2, "the week after next")
                case .nextWeek: found = whole(.weekOfYear, back: -1, "next week")
                case .nextMonth: found = whole(.month, back: -1, "next month")
                case .nextYear: found = year(this + 1, "next year")
                case .weekend:
                    // From Monday to Friday the coming one, then this one.
                    found = here.date(byAdding: .day, value: 5 - weekday, to: today).flatMap { saturday in
                        here.date(byAdding: .day, value: 1, to: saturday).map { dates(saturday, $0, "the weekend") }
                    }
                }
                if let found { return [found] }
            }
        }
        if dayBeforeYesterday.contains(where: { text.contains(" \($0) ") }), let day = here.date(byAdding: .day, value: -2, to: today) {
            return [AskedPeriod(name: "on \(iso(day)) (the day before yesterday)", first: iso(day), last: iso(day))]
        }
        // Yesterday in French is "here" in German and Dutch.
        let isHier = text.contains(" hier ") && text.contains(" combien ")
        for (kind, phrases) in spoken where phrases.contains(where: { text.contains(" \($0) ") }) || (kind == .yesterday && isHier) {
            let found: AskedPeriod?
            switch kind {
            case .lastMonth: found = whole(.month, back: 1, "last month")
            case .thisMonth: found = whole(.month, back: 0, "this month")
            case .lastWeek: found = whole(.weekOfYear, back: 1, "last week")
            case .thisWeek: found = whole(.weekOfYear, back: 0, "this week")
            case .lastYear: found = year(this - 1, "last year")
            case .thisYear: found = year(this, "this year")
            case .today: found = AskedPeriod(name: "on \(iso(today)) (today)", first: iso(today), last: iso(today))
            case .yesterday:
                found = here.date(byAdding: .day, value: -1, to: today).map { AskedPeriod(name: "on \(iso($0)) (yesterday)", first: iso($0), last: iso($0)) }
            }
            if let found { return [found] }
        }
        // "Last weekend" was given the coming one's plans, and no emails.
        if isLastWeekend || spokenAhead.contains(where: { kind, phrases in kind == .weekend && phrases.contains { text.contains(" \($0) ") } }) {
            let back = weekday >= 5 && !isLastWeekend ? weekday - 5 : weekday + 2
            if let saturday = here.date(byAdding: .day, value: -back, to: today), let sunday = here.date(byAdding: .day, value: 1, to: saturday) {
                return [dates(saturday, sunday, isLastWeekend ? "last weekend" : "the weekend")]
            }
        }
        let words = text.split(separator: " ")
        // "Q3", of this year unless it is still to come.
        let quarters = words.indices.compactMap { index -> AskedPeriod? in
            let word = words[index]
            guard word.count == 2, word.first == "q", let quarter = Int(word.dropFirst()), (1...4).contains(quarter) else { return nil }
            let month = quarter * 3 - 2
            let said = words.dropFirst(index + 1).first.flatMap { asYear($0) }
            let year = said ?? (month > here.component(.month, from: today) ? this - 1 : this)
            return AskedPeriod(name: "in Q\(quarter) \(year)", first: String(format: "%04d-%02d-01", year, month), last: String(format: "%04d-%02d-31", year, month + 2))
        }
        if !quarters.isEmpty { return quarters }
        return words.compactMap { asYear($0) }.map { year($0) }
    }

    /// The year of "last year" or "this year" at the start or the end of a few
    /// folded words, for "March last year".
    static func yearSaid(in text: String, this year: Int) -> Int? {
        for (kind, phrases) in spoken where kind == .lastYear || kind == .thisYear {
            if phrases.contains(where: { text.contains(" \($0) ") }) { return kind == .lastYear ? year - 1 : year }
        }
        return nil
    }

    private static func asYear(_ word: Substring) -> Int? {
        word.count == 4 && (word.hasPrefix("19") || word.hasPrefix("20")) ? Int(word) : nil
    }

    private static func counted(in text: String, by patterns: [NSRegularExpression]) -> (number: Int, word: String)? {
        guard let match = patterns.lazy.compactMap({ $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) }).first,
              let digits = Range(match.range(at: 1), in: text), let number = Int(text[digits]), (1...1000).contains(number),
              let word = Range(match.range(at: 2), in: text) else { return nil }
        return (number, String(text[word]))
    }

    private static let numbers: [String: Int] = {
        var result: [String: Int] = [:]
        for language in [
            "two three four five six seven eight nine ten eleven twelve", "zwei drei vier fünf sechs sieben acht neun zehn elf zwölf",
            "deux trois quatre cinq six sept huit neuf dix onze douze", "dos tres cuatro cinco seis siete ocho nueve diez once doce",
            "два три четири пет шест седем осем девет десет единадесет дванадесет", "две",
        ] {
            for (index, word) in language.split(separator: " ").enumerated() { result[MonthNames.folded(String(word))] = index + 2 }
        }
        return result
    }()

    // MARK: - Months

    private static let monthNames = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
    ]

    private static func month(_ number: Int, of year: String) -> AskedPeriod {
        let month = year + (number < 10 ? "-0" : "-") + String(number)
        return AskedPeriod(name: "in \(monthNames[number - 1])" + (year.isEmpty ? "" : " \(year)"),
                           first: year.isEmpty ? month : month + "-01", last: year.isEmpty ? month : month + "-31")
    }

    private static func months(in question: String) -> [AskedPeriod] {
        var found: [AskedPeriod] = []
        for (index, name) in monthNames.enumerated() {
            // "may" is mostly a verb.
            // "in Jan", but not Jan herself.
            let short = name.prefix(3) + (name == "September" ? "t?" : "")
            let pattern = name == "May" ? #"\b(?:(?i:(?:in|during|since) may)|(?:for|of|and) May)\b(?: (\d{4}))?"#
                : "(?i)\\b(?:\(name)|(?<=\\b(?:in|during|since) )\(short))\\b\\.?(?: (\\d{4}))?"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: question, range: NSRange(question.startIndex..., in: question)) {
                let month = month(index + 1, of: Range(match.range(at: 1), in: question).map { String(question[$0]) } ?? "")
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
            let month = month(number, of: words.dropFirst(index + 1).prefix(2).first { $0.count == 4 && $0.allSatisfy(\.isNumber) } ?? "")
            if !found.contains(month) { found.append(month) }
        }
        return found
    }

    private static let english: Set<String> = ["how", "what", "the", "did", "much", "many", "which", "show", "my", "were", "from"]

    // MARK: - Words

    private enum Kind { case lastMonth, thisMonth, lastWeek, thisWeek, lastYear, thisYear, yesterday, today }

    private static func list(_ phrases: String) -> [String] { phrases.components(separatedBy: "|").map(MonthNames.folded) }

    private static let spoken: [(Kind, [String])] = [
        (.lastMonth, list("last month|previous month|миналия месец|миналият месец|предишния месец|предния месец|letzten monat|letzter monat|vergangenen monat|vorigen monat|mois dernier|mois passé|mes pasado|mese scorso|mês passado|vorige maand|afgelopen maand|zeszłym miesiącu|ubiegłym miesiącu|прошлом месяце|прошлый месяц|минулого місяця|минулому місяці|luna trecută|geçen ay|förra månaden|sidste måned|forrige måned|minulý měsíc|minulém měsíci|prošli mesec|prošli mjesec|prošlog mjeseca")),
        (.thisMonth, list("this month|този месец|тоя месец|diesen monat|diesem monat|ce mois|ce mois ci|este mes|questo mese|deze maand|tym miesiącu|этом месяце|этот месяц|цього місяця|luna aceasta|bu ay|den här månaden|denne måned|tento měsíc|tomto měsíci|ovaj mesec|ovaj mjesec|ovog mjeseca")),
        (.lastWeek, list("last week|previous week|миналата седмица|предишната седмица|letzte woche|letzter woche|vergangene woche|semaine dernière|semana pasada|settimana scorsa|semana passada|vorige week|afgelopen week|zeszłym tygodniu|ubiegłym tygodniu|прошлой неделе|прошлую неделю|минулого тижня|săptămâna trecută|geçen hafta|förra veckan|sidste uge|forrige uke|minulý týden|prošle nedelje|prošli tjedan")),
        (.thisWeek, list("this week|тази седмица|diese woche|dieser woche|cette semaine|esta semana|questa settimana|deze week|tym tygodniu|этой неделе|эту неделю|цього тижня|săptămâna aceasta|bu hafta|den här veckan|denne uge|denne uken|tento týden|ove nedelje|ovaj tjedan")),
        (.lastYear, list("last year|previous year|миналата година|предишната година|letztes jahr|letzten jahr|letzten jahres|vergangenes jahr|vergangenen jahres|année dernière|an dernier|año pasado|anno scorso|ano passado|vorig jaar|afgelopen jaar|zeszłym roku|ubiegłym roku|прошлом году|прошлый год|прошлого года|минулого року|anul trecut|geçen yıl|förra året|sidste år|i fjor|loni|prošle godine")),
        (.thisYear, list("this year|тази година|dieses jahr|diesem jahr|cette année|este año|quest anno|este ano|dit jaar|tym roku|этом году|этот год|цього року|anul acesta|bu yıl|i år|letos|ove godine")),
        (.yesterday, list("yesterday|вчера|gestern|ayer|ieri|ontem|gisteren|wczoraj|вчора|igår|i går|včera|juče|jučer")),
        (.today, list("today|днес|heute|aujourd hui|hoy|oggi|hoje|vandaag|dzisiaj|dziś|сегодня|сьогодні|astăzi|azi|bugün|idag|i dag|dnes|danas")),
    ]

    private static let dayBeforeYesterday = list("day before yesterday|vorgestern|avant hier|anteayer|antes de ayer|завчера|онзи ден|позавчера|eergisteren|przedwczoraj")
    private static let lastWeekend = list("last weekend|past weekend|previous weekend|letztes wochenende|letzten wochenende|vergangenes wochenende|week end dernier|weekend dernier|fin de semana pasado|weekend scorso|fine settimana scorso|миналия уикенд|миналият уикенд|прошлые выходные|прошлых выходных|vorig weekend|afgelopen weekend")

    private enum KindAhead { case dayAfterTomorrow, tomorrow, tonight, weekAfterNext, nextWeek, nextMonth, nextYear, weekend }

    private static let spokenAhead: [(KindAhead, [String])] = [
        (.dayAfterTomorrow, list("day after tomorrow|вдругиден|übermorgen|après demain|pasado mañana|dopodomani|depois de amanhã|overmorgen|pojutrze|послезавтра|післязавтра")),
        (.tomorrow, list("tomorrow|утре|morgen|demain|mañana|domani|amanhã|jutro|завтра|i morgen|imorgon|zítra|sutra|mâine|yarın")),
        (.tonight, list("tonight|this evening|this afternoon|this morning|довечера|heute abend|ce soir|esta noche|stasera|hoje à noite|vanavond|dziś wieczorem|сегодня вечером|сьогодні ввечері")),
        (.weekAfterNext, list("week after next|по следващата седмица|übernächste woche|übernächster woche")),
        (.nextWeek, list("next week|coming week|week after this|следващата седмица|другата седмица|идната седмица|nächste woche|nächster woche|kommende woche|kommenden woche|semaine prochaine|próxima semana|semana que viene|settimana prossima|prossima settimana|semana que vem|volgende week|komende week|przyszłym tygodniu|następnym tygodniu|следующей неделе|следующую неделю|наступного тижня|neste uge|neste uke|nästa vecka|příští týden|sljedeći tjedan|sledeće nedelje|săptămâna viitoare|gelecek hafta")),
        (.nextMonth, list("next month|coming month|следващия месец|следващият месец|другия месец|nächsten monat|nächster monat|kommenden monat|mois prochain|próximo mes|mes que viene|mese prossimo|prossimo mese|próximo mês|mês que vem|volgende maand|komende maand|przyszłym miesiącu|następnym miesiącu|следующем месяце|следующий месяц|наступного місяця|næste måned|neste måned|nästa månad|příští měsíc|luna viitoare|gelecek ay")),
        (.nextYear, list("next year|следващата година|догодина|nächstes jahr|nächsten jahr|année prochaine|an prochain|próximo año|año que viene|anno prossimo|prossimo anno|próximo ano|ano que vem|volgend jaar|przyszłym roku|następnym roku|следующем году|наступного року|næste år|neste år|nästa år|příští rok|anul viitor|gelecek yıl")),
        (.weekend, list("weekend|week end|уикенда|уикенд|wochenende|fin de semana|fine settimana|fim de semana|weekendzie|выходные|выходных|вихідні|vikend|víkend|helgen")),
    ]

    private static let countedWeeks = Set(list("week|weeks|седмици|недель|недели|wochen|semaines|semanas|settimane|weken|tygodni|тижнів"))
    private static let countedMonths = Set(list("month|months|месеца|месяца|месяцев|monate|monaten|mois|meses|mesi|maanden|miesięcy|miesiące|місяців|місяці"))
    private static let countedDays = list("day|days|дни|дена|дней|дня|tage|tagen|jours|días|giorni|dagen|dni|днів")

    /// "the next 7 days", "die nächsten 7 Tage"
    /// "in 2 weeks", "след 3 дни"
    private static let inCounts: [NSRegularExpression] = {
        let units = "(" + (countedDays + countedWeeks.sorted() + countedMonths.sorted()).joined(separator: "|") + ")"
        let within = list("in|след|dans|en|dentro de|tra|fra|em|over|za|через").joined(separator: "|")
        return [" (?:\(within)) (\\d{1,3}) \(units) "].compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let nextCounts: [NSRegularExpression] = {
        let units = "(" + (countedDays + countedWeeks.sorted() + countedMonths.sorted()).joined(separator: "|") + ")"
        let next = "(?:" + list("next|coming|следващите|идните|nächsten|kommenden|prochains|prochaines|próximos|próximas|prossimi|prossime|komende|volgende|najbliższych|najbliższe|следующие|ближайшие|наступні").joined(separator: "|") + ")"
        return [" \(next) (\\d{1,4}) \(units) ", " (\\d{1,4}) \(next) \(units) "].compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    /// "the last 30 days", "les 30 derniers jours"
    private static let counts: [NSRegularExpression] = {
        let units = "(" + (countedDays + countedWeeks.sorted() + countedMonths.sorted()).joined(separator: "|") + ")"
        let last = "(?:" + list("last|past|previous|последните|последние|последних|letzten|letzte|vergangenen|derniers|dernières|últimos|últimas|ultimi|ultime|afgelopen|laatste|ostatnich|ostatnie|останні|останніх").joined(separator: "|") + ")"
        return [" \(last) (\\d{1,4}) \(units) ", " (\\d{1,4}) \(last) \(units) "].compactMap { try? NSRegularExpression(pattern: $0) }
    }()
}
