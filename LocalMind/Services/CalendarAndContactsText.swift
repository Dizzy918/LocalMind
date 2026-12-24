//
//  CalendarAndContactsText.swift
//  LocalMind
//
//  Calendars (.ics) and contacts (.vcf) as text to ask about: "When is my
//  next dentist appointment?" "What's Ana's address?" Both are the same kind
//  of file, one property a line, made for programs: a time was
//  "20270114T090000Z" and a repeat "FREQ=WEEKLY;BYDAY=TU".
//

import Foundation

nonisolated enum CalendarAndContactsText {
    // MARK: - Calendars

    /// How a calendar's text begins, for `CalendarQuestions` to know it by.
    static let opening = "# Calendar:"

    /// Each event and to-do, its times those of this Mac's time zone. What's
    /// still to come is first: of a file too long to send whole, the end is
    /// left out, and the end used to be next week.
    static func calendar(_ text: String, today: Date = Date(), timeZone: TimeZone = .current) -> String? {
        var name: String?
        var entries: [(start: Date, text: String)] = []
        var past: [(start: Date, text: String)] = []
        let now = Day(today, in: timeZone)
        let items = items(in: text, kinds: ["VEVENT", "VTODO", "VCALENDAR"])
        // One choir practice moved to Wednesday is an event of its own, and
        // no longer on its Tuesday.
        let moved = Dictionary(grouping: items.filter { $0["RECURRENCE-ID"] != nil }) { $0["UID"]?.value ?? "" }
            .mapValues { $0.compactMap { $0["RECURRENCE-ID"] } }
        for item in items {
            if item.kind == "VCALENDAR" {
                name = name ?? item["X-WR-CALNAME"]?.plain ?? item["NAME"]?.plain
                continue
            }
            guard let entry = entry(for: item, moved: item["RECURRENCE-ID"] == nil ? moved[item["UID"]?.value ?? ""] ?? [] : [], timeZone: timeZone) else { continue }
            let isPast = CalendarQuestions.calendar(in: entry.text).events.first.map {
                $0.last < now && CalendarQuestions.days(of: $0, from: now, to: now + 3_000).isEmpty
            } ?? false
            if isPast { past.append((entry.start ?? .distantPast, entry.text)) } else { entries.append((entry.start ?? .distantFuture, entry.text)) }
        }
        guard !entries.isEmpty || !past.isEmpty else { return nil }
        // In the file's order where two are at the same time.
        let ahead = entries.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element.text)
        let before = past.enumerated().sorted { ($1.element.start, $0.offset) < ($0.element.start, $1.offset) }.map(\.element.text)
        return ([(opening + " " + (name ?? "")).trimmingCharacters(in: .whitespaces)] + ahead
            + (before.isEmpty ? [] : ["## Over by \(now.said), the latest first"]) + before).joined(separator: "\n\n")
    }

    private static func entry(for item: Item, moved: [Property], timeZone: TimeZone) -> (start: Date?, text: String)? {
        let title = item["SUMMARY"]?.plain ?? ""
        let isToDo = item.kind == "VTODO"
        let start = item["DTSTART"].flatMap { Moment($0, timeZone: timeZone) }
        let due = item["DUE"].flatMap { Moment($0, timeZone: timeZone) }
        guard !title.isEmpty || start != nil else { return nil }
        var first = title.isEmpty ? "Untitled" : title
        if isToDo {
            first = "To do: " + first
            if let due { first += ", due \(due.said())" }
            if item["COMPLETED"] != nil || item["STATUS"]?.plain == "COMPLETED" { first += " (done)" }
        } else if let start {
            first = when(start, item, timeZone: timeZone) + ": " + first
            if item["STATUS"]?.plain.uppercased() == "CANCELLED" { first += " (cancelled)" }
        }
        var lines = [first]
        if let place = item["LOCATION"]?.plain.onOneLine, !place.isEmpty { lines.append("Place: \(place)") }
        if let rule = item["RRULE"].flatMap({ repeats($0.value, timeZone: timeZone) }) {
            let skipped = (item.all("EXDATE") + moved).flatMap { day in day.value.split(separator: ",").compactMap { Moment(day.with(String($0)), timeZone: timeZone) } }
                .sorted { $0.date < $1.date }.suffix(40).map { $0.day() }
            lines.append("Repeats \(rule)" + (skipped.isEmpty ? "" : ", but not on \(skipped.joined(separator: "; "))"))
        }
        let people = (item.all("ORGANIZER") + item.all("ATTENDEE")).map(\.person)
        let named = people.enumerated().filter { !$0.element.isEmpty && people.firstIndex(of: $0.element) == $0.offset }.map(\.element)
        if !named.isEmpty { lines.append("With: " + named.prefix(20).joined(separator: ", ") + (named.count > 20 ? " and \(named.count - 20) more" : "")) }
        if let link = item["URL"]?.value, !link.isEmpty { lines.append("Link: \(link)") }
        if let notes = item["DESCRIPTION"]?.plain.withoutBlankLines, !notes.isEmpty { lines.append("Notes: \(notes)") }
        return (start?.date ?? due?.date, lines.joined(separator: "\n"))
    }

    /// "Thursday, 14 January 2027, 10:00 to 10:45"
    private static func when(_ start: Moment, _ item: Item, timeZone: TimeZone) -> String {
        var end = item["DTEND"].flatMap { Moment($0, timeZone: timeZone) }
        if end == nil, let length = item["DURATION"].flatMap({ seconds($0.value) }) {
            end = Moment(date: start.date.addingTimeInterval(length), isDay: start.isDay, timeZone: start.timeZone)
        }
        if start.isDay {
            // The day an all-day event ends on is the one after its last.
            guard let end, let last = start.calendar.date(byAdding: .day, value: -1, to: end.date), last > start.date else {
                return "\(start.day()) (all day)"
            }
            return "\(start.day()) to \(Moment(date: last, isDay: true, timeZone: start.timeZone).day()) (all day)"
        }
        guard let end, end.date > start.date else { return start.said() }
        return start.said() + " to " + (end.day() == start.day() ? end.time() : end.said())
    }

    /// "P1DT2H30M" in seconds.
    private static func seconds(_ text: String) -> TimeInterval? {
        guard text.contains("P"), !text.hasPrefix("-") else { return nil }
        var total = 0.0, digits = ""
        for character in text {
            if character.isNumber { digits.append(character); continue }
            let count = Double(digits) ?? 0
            digits = ""
            switch character {
            case "W": total += count * 604_800
            case "D": total += count * 86_400
            case "H": total += count * 3_600
            case "M": total += count * 60
            case "S": total += count
            default: break
            }
        }
        return total
    }

    static let places = ["1": "first", "2": "second", "3": "third", "4": "fourth", "5": "fifth", "-1": "last", "-2": "last but one"]

    /// "every 2 weeks on Tuesday and Thursday until 30 June 2027"
    private static func repeats(_ rule: String, timeZone: TimeZone) -> String? {
        var parts: [String: String] = [:]
        for part in rule.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { parts[pair[0].uppercased()] = pair[1] }
        }
        let units = ["DAILY": "day", "WEEKLY": "week", "MONTHLY": "month", "YEARLY": "year", "HOURLY": "hour"]
        guard let unit = parts["FREQ"].flatMap({ units[$0.uppercased()] }) else { return nil }
        let step = parts["INTERVAL"].flatMap { Int($0) } ?? 1
        var said = step == 1 ? "every \(unit)" : "every \(step) \(unit)s"
        let days = ["MO": "Monday", "TU": "Tuesday", "WE": "Wednesday", "TH": "Thursday", "FR": "Friday", "SA": "Saturday", "SU": "Sunday"]
        // The last working day of a month and the like: as the file has it.
        if ["BYSETPOS", "BYWEEKNO", "BYYEARDAY", "BYHOUR"].contains(where: { parts[$0] != nil }) || (parts["BYMONTH"] ?? "").contains(",")
            || (unit != "year" && parts["BYMONTH"] != nil) {
            return "every \(unit) by the rule \(rule)"
        }
        let on = (parts["BYDAY"] ?? "").split(separator: ",").compactMap { day -> String? in
            guard let name = days[String(day.suffix(2)).uppercased()] else { return nil }
            let place = String(day.dropLast(2)).replacingOccurrences(of: "+", with: "")
            return place.isEmpty ? name : places[place].map { "the \($0) \(name)" }
        }
        if !on.isEmpty {
            said += " on " + on.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        } else if let dates = parts["BYMONTHDAY"], unit != "year" {
            said += " on day " + dates.replacingOccurrences(of: ",", with: ", ").replacingOccurrences(of: "-1", with: "last")
        }
        if let count = parts["COUNT"] { said += ", \(count) times in all" }
        if let until = parts["UNTIL"].flatMap({ Moment(Property(name: "UNTIL", value: $0), timeZone: timeZone) }) { said += " until \(until.day())" }
        return said
    }

    /// A time as a calendar has it, in this Mac's time zone, or a whole day.
    private struct Moment {
        let date: Date
        let isDay: Bool
        let timeZone: TimeZone

        init(date: Date, isDay: Bool, timeZone: TimeZone) {
            self.date = date
            self.isDay = isDay
            self.timeZone = timeZone
        }

        init?(_ property: Property, timeZone here: TimeZone) {
            let digits = property.value.filter(\.isNumber)
            guard digits.count == 8 || digits.count == 12 || digits.count == 14 else { return nil }
            func number(_ from: Int, _ count: Int) -> Int { Int(digits.dropFirst(from).prefix(count)) ?? 0 }
            isDay = digits.count == 8
            // A zone nobody here knows: the time as it's written is the best
            // guess.
            let zone = property.value.hasSuffix("Z") ? TimeZone.gmt : property.parameters["TZID"].flatMap(Self.zone) ?? here
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = isDay ? here : zone
            guard (1...12).contains(number(4, 2)), (1...31).contains(number(6, 2)), let date = calendar.date(from: DateComponents(
                year: number(0, 4), month: number(4, 2), day: number(6, 2), hour: isDay ? 0 : number(8, 2), minute: isDay ? 0 : number(10, 2)
            )) else { return nil }
            self.date = date
            timeZone = here
        }

        /// "Europe/Sofia", with somebody's prefix before it, or a name of
        /// Windows', as in every invitation from Outlook.
        private static func zone(_ name: String) -> TimeZone? {
            TimeZone(identifier: name) ?? TimeZone(identifier: name.split(separator: "/").suffix(2).joined(separator: "/"))
                ?? windowsZones[name].flatMap { TimeZone(identifier: $0) }
        }

        var calendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar
        }

        private func written(_ format: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter.string(from: date)
        }

        func day() -> String { written("EEEE, d MMMM yyyy") }
        func time() -> String { written("HH:mm") }
        func said() -> String { isDay ? day() : day() + ", " + time() }
    }

    /// Windows' names for time zones, from Unicode's CLDR.
    private static let windowsZones: [String: String] = {
        let pairs = windowsNames.split(whereSeparator: { $0 == ";" || $0 == "\n" }).map { $0.split(separator: "=").map(String.init) }
        return Dictionary(pairs.filter { $0.count == 2 }.map { ($0[0], $0[1]) }) { first, _ in first }
    }()

    private static let windowsNames = """
    Aleutian Standard Time=America/Adak;Hawaiian Standard Time=Pacific/Honolulu;Marquesas Standard Time=Pacific/Marquesas
    Alaskan Standard Time=America/Anchorage;Pacific Standard Time (Mexico)=America/Tijuana;Pacific Standard Time=America/Los_Angeles
    US Mountain Standard Time=America/Phoenix;Mountain Standard Time (Mexico)=America/Mazatlan;Mountain Standard Time=America/Denver
    British Columbia Standard Time=America/Vancouver;Yukon Standard Time=America/Whitehorse;Alberta Standard Time=America/Edmonton
    Central America Standard Time=America/Guatemala;Central Standard Time=America/Chicago;Easter Island Standard Time=Pacific/Easter
    Central Standard Time (Mexico)=America/Mexico_City;Canada Central Standard Time=America/Regina;Manitoba Standard Time=America/Winnipeg
    SA Pacific Standard Time=America/Bogota;Eastern Standard Time (Mexico)=America/Cancun;Eastern Standard Time=America/New_York
    Haiti Standard Time=America/Port-au-Prince;Cuba Standard Time=America/Havana;US Eastern Standard Time=America/Indianapolis
    Turks And Caicos Standard Time=America/Grand_Turk;Paraguay Standard Time=America/Asuncion;Atlantic Standard Time=America/Halifax
    Venezuela Standard Time=America/Caracas;Central Brazilian Standard Time=America/Cuiaba;SA Western Standard Time=America/La_Paz
    Pacific SA Standard Time=America/Santiago;Newfoundland Standard Time=America/St_Johns;Tocantins Standard Time=America/Araguaina
    E. South America Standard Time=America/Sao_Paulo;SA Eastern Standard Time=America/Cayenne;Argentina Standard Time=America/Buenos_Aires
    Greenland Standard Time=America/Godthab;Montevideo Standard Time=America/Montevideo;Magallanes Standard Time=America/Punta_Arenas
    Saint Pierre Standard Time=America/Miquelon;Bahia Standard Time=America/Bahia;Azores Standard Time=Atlantic/Azores
    Cape Verde Standard Time=Atlantic/Cape_Verde;GMT Standard Time=Europe/London;Greenwich Standard Time=Atlantic/Reykjavik
    Sao Tome Standard Time=Africa/Sao_Tome;Morocco Standard Time=Africa/Casablanca;W. Europe Standard Time=Europe/Berlin
    Central Europe Standard Time=Europe/Budapest;Romance Standard Time=Europe/Paris;Central European Standard Time=Europe/Warsaw
    W. Central Africa Standard Time=Africa/Lagos;Jordan Standard Time=Asia/Amman;GTB Standard Time=Europe/Bucharest
    Middle East Standard Time=Asia/Beirut;Egypt Standard Time=Africa/Cairo;E. Europe Standard Time=Europe/Chisinau
    Syria Standard Time=Asia/Damascus;West Bank Standard Time=Asia/Hebron;South Africa Standard Time=Africa/Johannesburg
    FLE Standard Time=Europe/Kiev;Israel Standard Time=Asia/Jerusalem;South Sudan Standard Time=Africa/Juba
    Kaliningrad Standard Time=Europe/Kaliningrad;Sudan Standard Time=Africa/Khartoum;Libya Standard Time=Africa/Tripoli
    Namibia Standard Time=Africa/Windhoek;Arabic Standard Time=Asia/Baghdad;Turkey Standard Time=Europe/Istanbul;Arab Standard Time=Asia/Riyadh
    Belarus Standard Time=Europe/Minsk;Russian Standard Time=Europe/Moscow;E. Africa Standard Time=Africa/Nairobi;Iran Standard Time=Asia/Tehran
    Arabian Standard Time=Asia/Dubai;Astrakhan Standard Time=Europe/Astrakhan;Azerbaijan Standard Time=Asia/Baku;Russia Time Zone 3=Europe/Samara
    Mauritius Standard Time=Indian/Mauritius;Saratov Standard Time=Europe/Saratov;Georgian Standard Time=Asia/Tbilisi
    Volgograd Standard Time=Europe/Volgograd;Caucasus Standard Time=Asia/Yerevan;Afghanistan Standard Time=Asia/Kabul
    West Asia Standard Time=Asia/Tashkent;Ekaterinburg Standard Time=Asia/Yekaterinburg;Pakistan Standard Time=Asia/Karachi
    Qyzylorda Standard Time=Asia/Qyzylorda;India Standard Time=Asia/Calcutta;Sri Lanka Standard Time=Asia/Colombo
    Nepal Standard Time=Asia/Katmandu;Central Asia Standard Time=Asia/Bishkek;Bangladesh Standard Time=Asia/Dhaka;Omsk Standard Time=Asia/Omsk
    Myanmar Standard Time=Asia/Rangoon;SE Asia Standard Time=Asia/Bangkok;Altai Standard Time=Asia/Barnaul;W. Mongolia Standard Time=Asia/Hovd
    North Asia Standard Time=Asia/Krasnoyarsk;N. Central Asia Standard Time=Asia/Novosibirsk;Tomsk Standard Time=Asia/Tomsk
    China Standard Time=Asia/Shanghai;North Asia East Standard Time=Asia/Irkutsk;Singapore Standard Time=Asia/Singapore
    W. Australia Standard Time=Australia/Perth;Taipei Standard Time=Asia/Taipei;Ulaanbaatar Standard Time=Asia/Ulaanbaatar
    Aus Central W. Standard Time=Australia/Eucla;Transbaikal Standard Time=Asia/Chita;Tokyo Standard Time=Asia/Tokyo
    North Korea Standard Time=Asia/Pyongyang;Korea Standard Time=Asia/Seoul;Yakutsk Standard Time=Asia/Yakutsk
    Cen. Australia Standard Time=Australia/Adelaide;AUS Central Standard Time=Australia/Darwin;E. Australia Standard Time=Australia/Brisbane
    AUS Eastern Standard Time=Australia/Sydney;West Pacific Standard Time=Pacific/Port_Moresby;Tasmania Standard Time=Australia/Hobart
    Vladivostok Standard Time=Asia/Vladivostok;Lord Howe Standard Time=Australia/Lord_Howe;Bougainville Standard Time=Pacific/Bougainville
    Russia Time Zone 10=Asia/Srednekolymsk;Magadan Standard Time=Asia/Magadan;Norfolk Standard Time=Pacific/Norfolk
    Sakhalin Standard Time=Asia/Sakhalin;Central Pacific Standard Time=Pacific/Guadalcanal;Russia Time Zone 11=Asia/Kamchatka
    New Zealand Standard Time=Pacific/Auckland;Fiji Standard Time=Pacific/Fiji;Chatham Islands Standard Time=Pacific/Chatham
    Tonga Standard Time=Pacific/Tongatapu;Samoa Standard Time=Pacific/Apia;Line Islands Standard Time=Pacific/Kiritimati
    """

    // MARK: - Contacts

    /// A paragraph for each person, with what Contacts knows of them but the
    /// picture.
    static func contacts(_ text: String) -> String? {
        let cards = items(in: text, kinds: ["VCARD"]).compactMap(card)
        return cards.isEmpty ? nil : cards.joined(separator: "\n\n")
    }

    private static func card(for item: Item) -> String? {
        let company = item["ORG"]?.fields.filter { !$0.isEmpty }.joined(separator: ", ") ?? ""
        // Family name, given name, others, before and after.
        let parts = item["N"]?.fields ?? []
        let order = [3, 1, 2, 0, 4].compactMap { parts.indices.contains($0) && !parts[$0].isEmpty ? parts[$0] : nil }
        let name = [item["FN"]?.plain.onOneLine ?? "", order.joined(separator: " "), company, item["EMAIL"]?.plain ?? ""].first { !$0.isEmpty }
        guard let name else { return nil }
        var lines = [name]
        func add(_ title: String, _ property: Property, _ value: String) {
            guard !value.isEmpty, value != name else { return }
            let label = item.label(of: property)
            let line = title + (label.isEmpty ? "" : " (\(label))") + ": " + value
            if !lines.contains(line) { lines.append(line) }
        }
        for property in item.properties {
            switch property.name {
            case "NICKNAME": add("Nickname", property, property.plain)
            case "ORG": add("Company", property, property.fields.filter { !$0.isEmpty }.joined(separator: ", "))
            case "TITLE": add("Job", property, property.plain)
            case "TEL": add("Phone", property, property.plain.replacingOccurrences(of: "tel:", with: ""))
            case "EMAIL": add("Email", property, property.plain)
            case "ADR":
                // Box, flat, street, town, region, postcode, country.
                let fields = property.fields
                let order = [2, 1, 0, 5, 3, 4, 6].compactMap { fields.indices.contains($0) ? fields[$0].onOneLine : nil }
                add("Address", property, order.filter { !$0.isEmpty }.joined(separator: ", "))
            case "BDAY": add("Birthday", property, day(property))
            case "ANNIVERSARY", "X-ANNIVERSARY": add("Anniversary", property, day(property))
            case "X-ABDATE": add("Date", property, day(property))
            case "X-ABRELATEDNAMES", "RELATED": add("Related", property, property.plain)
            case "URL": add("Web page", property, property.plain)
            case "NOTE": add("Note", property, property.plain.withoutBlankLines)
            default: break
            }
        }
        return lines.joined(separator: "\n")
    }

    /// "1990-05-03", "19900503" or, without a year, "--0503" and Apple's
    /// 1604 as "3 May 1990" or "3 May".
    private static func day(_ property: Property) -> String {
        let text = property.plain
        let digits = String(text.prefix { $0 != "T" }.filter(\.isNumber))
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let isWhole = digits.count == 8
        guard isWhole || (digits.count == 4 && text.hasPrefix("--")), let month = Int(digits.suffix(4).prefix(2)), (1...12).contains(month),
              let day = Int(digits.suffix(2)) else { return text }
        let year = isWhole ? String(digits.prefix(4)) : ""
        return "\(day) \(months[month - 1])" + (year.isEmpty || year == property.parameters["X-APPLE-OMIT-YEAR"] || year == "1604" ? "" : " \(year)")
    }

    // MARK: - Reading the files

    private struct Property {
        var group = ""
        var name: String
        /// Upper-case names. Several TYPEs are kept one after another.
        var parameters: [String: String] = [:]
        var value: String

        func with(_ value: String) -> Property {
            var copy = self
            copy.value = value
            return copy
        }

        var plain: String { Self.unescaped(value) }

        /// "Petrova;Ana;;;" in its parts.
        var fields: [String] {
            var fields = [""], isEscaped = false
            for character in value {
                if character == ";", !isEscaped { fields.append(""); continue }
                fields[fields.count - 1].append(character)
                isEscaped = character == "\\" && !isEscaped
            }
            return fields.map(Self.unescaped)
        }

        /// Who an event is with: a name, or the address after "mailto:".
        var person: String {
            if let name = parameters["CN"], !name.isEmpty { return name }
            return value.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
        }

        private static func unescaped(_ text: String) -> String {
            guard text.contains("\\") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            var result = "", isEscaped = false
            for character in text {
                if isEscaped {
                    result.append(character == "n" || character == "N" ? "\n" : character)
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else {
                    result.append(character)
                }
            }
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct Item {
        let kind: String
        var properties: [Property] = []

        subscript(name: String) -> Property? { properties.first { $0.name == name } }
        func all(_ name: String) -> [Property] { properties.filter { $0.name == name } }

        /// "mobile", or a label of one's own, which Contacts writes on a
        /// line beside it.
        func label(of property: Property) -> String {
            if !property.group.isEmpty, let own = properties.first(where: { $0.group == property.group && $0.name == "X-ABLABEL" })?.plain, !own.isEmpty {
                return own.replacingOccurrences(of: "_$!<", with: "").replacingOccurrences(of: ">!$_", with: "").lowercased()
            }
            let types = (property.parameters["TYPE"] ?? "").lowercased().split(separator: ",").map(String.init)
            let names = ["cell": "mobile", "iphone": "iPhone"]
            return types.filter { !["pref", "voice", "internet", "x-internet"].contains($0) }.map { names[$0] ?? $0 }.joined(separator: ", ")
        }
    }

    /// The blocks of some kinds, without what's inside others: an alarm in
    /// an event has a description of its own.
    private static func items(in text: String, kinds: Set<String>) -> [Item] {
        var open: [Item] = []
        var done: [Item] = []
        for line in lines(of: text) {
            guard let property = property(from: line) else { continue }
            if property.name == "BEGIN" {
                open.append(Item(kind: property.value.uppercased().trimmingCharacters(in: .whitespaces)))
            } else if property.name == "END" {
                if let item = open.popLast(), kinds.contains(item.kind) { done.append(item) }
            } else if !open.isEmpty {
                open[open.count - 1].properties.append(property)
            }
        }
        return done
    }

    /// Lines as they were before being folded at 75 characters.
    private static func lines(of text: String) -> [String] {
        var lines: [String] = []
        var isQuoted = false
        text.enumerateLines { line, _ in
            if let last = lines.last, isQuoted, last.hasSuffix("=") {
                lines[lines.count - 1] = String(last.dropLast()) + line
            } else if let first = line.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += line.dropFirst()
            } else {
                lines.append(line)
                isQuoted = line.prefix { $0 != ":" }.uppercased().contains("QUOTED-PRINTABLE")
            }
        }
        return lines
    }

    private static func property(from line: String) -> Property? {
        // The first colon that isn't in a quoted parameter.
        var isQuoted = false
        var pieces: [String] = [""]
        var value: Substring?
        for index in line.indices {
            let character = line[index]
            if character == "\"" { isQuoted.toggle(); continue }
            if !isQuoted, character == ":" { value = line[line.index(after: index)...]; break }
            if !isQuoted, character == ";" { pieces.append(""); continue }
            pieces[pieces.count - 1].append(character)
        }
        guard let value, let first = pieces.first, !first.isEmpty else { return nil }
        let name = first.split(separator: ".", maxSplits: 1).map(String.init)
        var property = Property(group: name.count == 2 ? name[0] : "", name: (name.last ?? "").uppercased(), value: String(value))
        for piece in pieces.dropFirst() {
            let pair = piece.split(separator: "=", maxSplits: 1).map(String.init)
            // Old cards have "TEL;CELL".
            let (key, said) = pair.count == 2 ? (pair[0].uppercased(), pair[1]) : ("TYPE", piece)
            property.parameters[key] = property.parameters[key].map { $0 + "," + said } ?? said
        }
        if (property.parameters["ENCODING"] ?? property.parameters["TYPE"] ?? "").uppercased().contains("QUOTED-PRINTABLE") {
            property.value = decoded(property.value)
        }
        return property
    }

    private static func decoded(_ text: String) -> String {
        var bytes: [UInt8] = []
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "="), rest.count >= 2, let code = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
                bytes.append(code)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension String {
    nonisolated var onOneLine: String {
        components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// So an entry stays one paragraph, and is found whole.
    nonisolated var withoutBlankLines: String {
        components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
