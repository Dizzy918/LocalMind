import Foundation

/// The Mac's own calendar and reminders, as the Today window shows them and
/// as a chat is told of them. A calendar could be asked about before, but only
/// one that had been exported to a file, which was out of date by the evening.
nonisolated struct Agenda: Equatable, Sendable {
    struct Event: Identifiable, Equatable, Sendable {
        /// Each day of a weekly event has the same id in the calendar.
        var id: String { "\(key) \(start.timeIntervalSince1970)" }
        var key: String
        var title: String
        var start: Date
        var end: Date
        var isAllDay = false
        var place = ""
        var people: [String] = []
        var notes = ""
        var link: URL?
        var calendar = ""
        /// Red, green and blue, as Calendar shows it.
        var color: [Double] = []
    }

    struct Task: Identifiable, Equatable, Sendable {
        var id: String
        var title: String
        var due: Date?
        var hasTime = false
        var list = ""
    }

    var events: [Event] = []
    var tasks: [Task] = []

    /// What's on `day`, whole days first.
    func events(on day: Date, calendar: Calendar = .current) -> [Event] {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        return events.filter { $0.start < end && ($0.end > start || $0.start >= start) }
            .sorted { ($0.isAllDay ? 0 : 1, $0.start, $0.title) < ($1.isAllDay ? 0 : 1, $1.start, $1.title) }
    }

    /// What's due on `day`; today, what's late as well.
    func tasks(on day: Date, now: Date = Date(), calendar: Calendar = .current) -> [Task] {
        let isToday = calendar.isDate(day, inSameDayAs: now)
        return tasks.filter { task in
            guard let due = task.due else { return false }
            return calendar.isDate(due, inSameDayAs: day) || (isToday && due < now)
        }
        .sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
    }

    /// Pairs of events that are at the same time.
    static func clashes(among events: [Event]) -> [(Event, Event)] {
        let timed = events.filter { !$0.isAllDay && $0.end > $0.start }.sorted { $0.start < $1.start }
        return timed.indices.flatMap { index in
            timed[(index + 1)...].prefix { $0.start < timed[index].end }.map { (timed[index], $0) }
        }
    }

    // MARK: - For the model

    /// Written as an exported calendar is, for `CalendarQuestions` to look
    /// days up in.
    func text(named name: String, timeZone: TimeZone = .current) -> String {
        let time = Self.clock(timeZone)
        func day(_ date: Date) -> String { Day(date, in: timeZone).said }
        let written = events.sorted { $0.start < $1.start }.map { event -> String in
            // A whole day ends as the next begins.
            let end = event.isAllDay ? max(event.start, event.end.addingTimeInterval(-1)) : event.end
            let isOneDay = day(event.start) == day(end)
            var line = day(event.start)
            if event.isAllDay {
                line += (isOneDay ? "" : " to " + day(end)) + " (all day)"
            } else {
                line += ", " + time.string(from: event.start)
                if event.end > event.start { line += " to " + (isOneDay ? "" : day(end) + ", ") + time.string(from: end) }
            }
            line += ": " + Self.line(event.title)
            if !event.place.isEmpty { line += "\nPlace: " + Self.line(event.place) }
            if !event.people.isEmpty { line += "\nWith: " + event.people.prefix(20).joined(separator: ", ") }
            return line
        }
        let toDo = tasks.compactMap { task -> String? in
            task.due.map { "To do: \(Self.line(task.title)), due \(day($0))" + (task.hasTime ? ", " + time.string(from: $0) : "") }
        }
        return ([CalendarAndContactsText.opening + " " + name] + written + toDo).joined(separator: "\n\n")
    }

    static let instructions = "You are a good personal assistant. You brief someone on their day from their calendar and to-dos, in a few plain sentences, and make nothing up."

    /// nil with nothing on that day.
    func briefing(on day: Date, now: Date = Date(), calendar: Calendar = .current) -> String? {
        let events = events(on: day, calendar: calendar), tasks = tasks(on: day, now: now, calendar: calendar)
        guard !events.isEmpty || !tasks.isEmpty else { return nil }
        let time = Self.clock(calendar.timeZone)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        var lines = [Day(day, in: calendar.timeZone).said + (isToday ? ", today. It is \(time.string(from: now)) now." : "")]
        if !events.isEmpty {
            lines.append("In the calendar:\n" + events.map { event in
                let when = event.isAllDay ? "All day" : "\(time.string(from: event.start)) to \(time.string(from: event.end))"
                var line = "- \(when): \(Self.line(event.title))"
                if !event.place.isEmpty { line += ", at \(Self.line(event.place))" }
                if !event.people.isEmpty { line += ", with \(event.people.prefix(6).joined(separator: ", "))" }
                if isToday, !event.isAllDay { line += event.end <= now ? " (over)" : event.start <= now ? " (going on now)" : "" }
                return line
            }.joined(separator: "\n"))
        }
        // Worked out here: small models miss them, or see some that aren't.
        let clashes = Self.clashes(among: events).prefix(3).map { "- \(Self.line($0.title)) and \(Self.line($1.title)) are at the same time" }
        if !clashes.isEmpty { lines.append("Clashes:\n" + clashes.joined(separator: "\n")) }
        if !tasks.isEmpty {
            let today = calendar.startOfDay(for: now)
            lines.append("To do:\n" + tasks.prefix(15).map { task in
                let isLate = task.due.map { $0 < today } ?? false
                return "- \(Self.line(task.title))" + (isLate ? " (late)" : task.hasTime ? task.due.map { " by " + time.string(from: $0) } ?? "" : "")
            }.joined(separator: "\n"))
        }
        lines.append("""
        Brief me on this day in 2 to 5 sentences, to be read or listened to. Say what matters first, name any clash, \
        and say which to-do fits where, if there's room. Only what's listed here. Write in the language most of it is written in. \
        No lists, no headings, no greeting.
        """)
        return lines.joined(separator: "\n\n")
    }

    /// What to ask to get ready for `event`.
    static func question(about event: Event, timeZone: TimeZone = .current) -> String {
        let time = clock(timeZone)
        var lines = ["Help me get ready for this: \(line(event.title))"]
        lines.append(Day(event.start, in: timeZone).said + (event.isAllDay ? "" : ", \(time.string(from: event.start)) to \(time.string(from: event.end))"))
        if !event.place.isEmpty { lines.append("Place: \(line(event.place))") }
        if !event.people.isEmpty { lines.append("With: \(event.people.prefix(20).joined(separator: ", "))") }
        if !event.notes.isEmpty { lines.append("\nWhat the invitation says:\n\(event.notes.prefix(2_000))") }
        lines.append("\nWhat should I think of beforehand, bring or decide, and what could I ask? Keep it short, and ask me if there’s something you need to know.")
        return lines.joined(separator: "\n")
    }

    /// The address of a video call in an invitation.
    static func call(in texts: [String]) -> URL? {
        let hosts = ["zoom.us/", "teams.microsoft.com/", "teams.live.com/", "meet.google.com/", "webex.com/", "whereby.com/", "meet.jit.si/", "facetime.apple.com/"]
        for text in texts {
            var rest = text[...]
            while let range = rest.range(of: "https://") {
                let address = rest[range.lowerBound...].prefix { !$0.isWhitespace && !"<>\"'".contains($0) }
                if hosts.contains(where: address.contains), let url = URL(string: address.trimmingCharacters(in: CharacterSet(charactersIn: ".,;)"))) { return url }
                rest = rest[range.upperBound...]
            }
        }
        return nil
    }

    /// The days from `day` on, `count` of them.
    static func days(from day: Date, count: Int, calendar: Calendar = .current) -> [Date] {
        (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: day)) }
    }

    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func clock(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter
    }
}

/// "Lunch with Ana tomorrow at 1pm", typed under the day.
nonisolated struct QuickEntry: Equatable, Sendable {
    var title: String
    var date: Date
    /// An event at a time; without one, something to do that day.
    var hasTime: Bool
    var length: TimeInterval = 3_600

    /// `text` without the words that said when, `range`, and without the "at"
    /// or "on" that then hangs in the air.
    static func title(of text: String, without range: Range<String.Index>) -> String {
        let hanging: Set = ["at", "on", "by", "from", "for", "um", "am", "bis", "à", "le", "el", "a", "il", "alle", "в", "на", "до", "от", "om", "op"]
        func trimmed(_ part: Substring, fromEnd: Bool) -> [Substring] {
            var words = part.split(whereSeparator: \.isWhitespace)
            while let word = fromEnd ? words.last : nil, hanging.contains(word.lowercased()) || word.allSatisfy(\.isPunctuation) { words.removeLast() }
            return words
        }
        let words = trimmed(text[..<range.lowerBound], fromEnd: true) + trimmed(text[range.upperBound...], fromEnd: false)
        let title = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–."))
        return title.prefix(1).uppercased() + title.dropFirst()
    }
}
