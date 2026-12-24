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

    /// The periods a question names, months by name before all others.
    static func periods(in question: String, today: Date = Date(), calendar: Calendar = .current) -> [AskedPeriod] {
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

        if let count = counts.lazy.compactMap({ $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) }).first,
           let digits = Range(count.range(at: 1), in: text), let number = Int(text[digits]), (1...1000).contains(number),
           let word = Range(count.range(at: 2), in: text).map({ String(text[$0]) }) {
            let unit: Calendar.Component = countedWeeks.contains(word) ? .weekOfYear : countedMonths.contains(word) ? .month : .day
            let said = "the last \(number) \(unit == .day ? "day" : unit == .month ? "month" : "week")\(number == 1 ? "" : "s")"
            return here.date(byAdding: unit, value: -number, to: today).map { [dates($0, today, said)] } ?? []
        }
        let this = here.component(.year, from: today)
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

    private static func asYear(_ word: Substring) -> Int? {
        word.count == 4 && (word.hasPrefix("19") || word.hasPrefix("20")) ? Int(word) : nil
    }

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
            let pattern = name == "May" ? #"\b(?:in|during|for|of|and) May\b(?: (\d{4}))?"# : "(?i)\\b\(name)\\b(?: (\\d{4}))?"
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

    private static let english: Set<String> = ["how", "what", "the", "did", "much", "many", "which", "show", "my", "was", "were", "is", "all", "from"]

    // MARK: - Words

    private enum Kind { case lastMonth, thisMonth, lastWeek, thisWeek, lastYear, thisYear, yesterday, today }

    private static func list(_ phrases: String) -> [String] { phrases.components(separatedBy: "|").map(MonthNames.folded) }

    private static let spoken: [(Kind, [String])] = [
        (.lastMonth, list("last month|previous month|миналия месец|миналият месец|предишния месец|предния месец|letzten monat|letzter monat|vergangenen monat|vorigen monat|mois dernier|mois passé|mes pasado|mese scorso|mês passado|vorige maand|afgelopen maand|zeszłym miesiącu|ubiegłym miesiącu|прошлом месяце|прошлый месяц|минулого місяця|минулому місяці|luna trecută|geçen ay|förra månaden|sidste måned|forrige måned|minulý měsíc|minulém měsíci|prošli mesec|prošli mjesec|prošlog mjeseca")),
        (.thisMonth, list("this month|този месец|тоя месец|diesen monat|diesem monat|ce mois|ce mois ci|este mes|questo mese|deze maand|tym miesiącu|этом месяце|этот месяц|цього місяця|luna aceasta|bu ay|den här månaden|denne måned|tento měsíc|tomto měsíci|ovaj mesec|ovaj mjesec|ovog mjeseca")),
        (.lastWeek, list("last week|previous week|миналата седмица|предишната седмица|letzte woche|letzter woche|vergangene woche|semaine dernière|semana pasada|settimana scorsa|semana passada|vorige week|afgelopen week|zeszłym tygodniu|ubiegłym tygodniu|прошлой неделе|прошлую неделю|минулого тижня|săptămâna trecută|geçen hafta|förra veckan|sidste uge|forrige uke|minulý týden|prošle nedelje|prošli tjedan")),
        (.thisWeek, list("this week|тази седмица|diese woche|dieser woche|cette semaine|esta semana|questa settimana|deze week|tym tygodniu|этой неделе|эту неделю|цього тижня|săptămâna aceasta|bu hafta|den här veckan|denne uge|denne uken|tento týden|ove nedelje|ovaj tjedan")),
        (.lastYear, list("last year|previous year|миналата година|предишната година|letztes jahr|letzten jahr|vergangenes jahr|année dernière|an dernier|año pasado|anno scorso|ano passado|vorig jaar|afgelopen jaar|zeszłym roku|ubiegłym roku|прошлом году|прошлый год|минулого року|anul trecut|geçen yıl|förra året|sidste år|i fjor|loni|prošle godine")),
        (.thisYear, list("this year|тази година|dieses jahr|diesem jahr|cette année|este año|quest anno|este ano|dit jaar|tym roku|этом году|этот год|цього року|anul acesta|bu yıl|i år|letos|ove godine")),
        (.yesterday, list("yesterday|вчера|gestern|ayer|ieri|ontem|gisteren|wczoraj|вчора|igår|i går|včera|juče|jučer")),
        (.today, list("today|днес|heute|aujourd hui|hoy|oggi|hoje|vandaag|dzisiaj|dziś|сегодня|сьогодні|astăzi|azi|bugün|idag|i dag|dnes|danas")),
    ]

    private static let countedWeeks = Set(list("week|weeks|седмици|недель|недели|wochen|semaines|semanas|settimane|weken|tygodni|тижнів"))
    private static let countedMonths = Set(list("month|months|месеца|месяца|месяцев|monate|monaten|mois|meses|mesi|maanden|miesięcy|miesiące|місяців|місяці"))
    private static let countedDays = list("day|days|дни|дена|дней|дня|tage|tagen|jours|días|giorni|dagen|dni|днів")

    /// "the last 30 days", "les 30 derniers jours"
    private static let counts: [NSRegularExpression] = {
        let units = "(" + (countedDays + countedWeeks.sorted() + countedMonths.sorted()).joined(separator: "|") + ")"
        let last = "(?:" + list("last|past|previous|последните|последние|последних|letzten|letzte|vergangenen|derniers|dernières|últimos|últimas|ultimi|ultime|afgelopen|laatste|ostatnich|ostatnie|останні|останніх").joined(separator: "|") + ")"
        return [" \(last) (\\d{1,4}) \(units) ", " (\\d{1,4}) \(last) \(units) "].compactMap { try? NSRegularExpression(pattern: $0) }
    }()
}
