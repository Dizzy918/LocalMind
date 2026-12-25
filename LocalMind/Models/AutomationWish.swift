//
//  AutomationWish.swift
//  LocalMind
//

import Foundation

/// An automation said in a sentence, "every weekday at 8, sum up bbc.com",
/// as a model takes it apart: what to do, and when.
nonisolated struct AutomationWish: Equatable, Sendable {
    var name = ""
    var task = ""
    /// nil when the sentence doesn't say how often.
    var frequency: ScheduledRun.Frequency?
    /// Of a weekly one, 1 for Sunday to 7 for Saturday.
    var weekdays: Set<Int> = []
    /// Of a monthly one, 31 for the last.
    var dayOfMonth: Int?
    /// Of one that runs once.
    var date: Date?
    var hour: Int?
    /// It starts with files that come into a folder, by what it's called.
    var isForFiles = false
    var folder: String?
    var fileNames = ""
    var minute = 0

    // Shown by example, and days are named, not counted: with the forms
    // described instead, small models gave the day after tomorrow for
    // tomorrow and took "every Friday" for a single one.
    static let system = """
    You turn a wish into a task that runs on a schedule.
    Reply in exactly this form, with these labels:
    Name: two to four words that sum the task up, without when it runs
    Task: the message to send to the assistant each time, such as "Suggest three recipes for dinner". Keep every detail, link and address, but leave out the days and times. Only when the wish says "remind me", it is "Write a short, friendly reminder to …". When it starts with a file, the assistant gets the file along with the message: "Give me the total of this file".
    When: when it runs, in 24-hour time, in the form these examples have:
    tonight at 9 = once today 21:00
    tomorrow at half past six = once tomorrow 18:30
    next Friday evening = once Friday 19:00
    on May 14 at 10 = once 2026-05-14 10:00
    every morning = daily 08:00
    every weekday at noon = weekdays 12:00
    every Friday evening = weekly Friday 19:00
    every Saturday = weekly Saturday
    on Mondays and Thursdays = weekly Monday, Thursday
    on the 15th of the month at 9 = monthly 15 09:00
    the last day of the month = monthly last
    when a file comes into Downloads = file in Downloads
    when a PDF lands in Downloads = file in Downloads named .pdf
    for every scan I put in my Bills folder = file in Bills
    a wish that says nothing about when = none
    Morning is 08:00, noon 12:00, afternoon 15:00, evening 19:00. With no time of day, leave the time out.
    Write nothing before or after that.
    """

    static func question(_ wish: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
        let today = "\(dayNames[(day.weekday ?? 1) - 1].capitalized) \(String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))"
        return """
        Today is \(today).

        The wish: \(wish)

        Write the name and the task in \(AgentOutline.languageName(of: wish) ?? "the language of the wish").
        """
    }

    private static let dayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    init(reading reply: String, now: Date = Date(), calendar: Calendar = .current) {
        var fields: [String: String] = [:]
        var last: String?
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            let marks = CharacterSet(charactersIn: " *_#`-\t")
            if let colon = line.firstIndex(of: ":"),
               case let label = line[..<colon].trimmingCharacters(in: marks).lowercased(),
               ["name", "task", "when"].contains(label), fields[label] == nil {
                fields[label] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " *`\t"))
                last = label
            } else if let last, last == "task" || fields[last]?.isEmpty == true {
                // A task in more than one line, or a value under its label.
                fields[last] = [fields[last] ?? "", line].filter { !$0.isEmpty }.joined(separator: "\n")
            }
        }
        name = String((fields["name"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \"“”„.")).prefix(60))
        task = (fields["task"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let when = fields["when"] ?? ""
        if let files = when.wholeMatch(of: #/(?i)(?:new\s+)?files?\s+in(?:to)?\s+(.+?)(?:\s+named\s+(.+))?/#) {
            isForFiles = true
            folder = String(files.1)
            let names = files.2.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”")) } ?? ""
            fileNames = ["any", "none", "*"].contains(names.lowercased()) ? "" : names
        } else {
            read(when: when.lowercased(), now: now, calendar: calendar)
        }
    }

    private mutating func read(when text: String, now: Date, calendar: Calendar) {
        if let time = text.firstMatch(of: #/(\d{1,2}):(\d{2})/#), let hour = Int(time.1), let minute = Int(time.2), hour < 24, minute < 60 {
            (self.hour, self.minute) = (hour, minute)
        }
        let today = calendar.startOfDay(for: now)
        let days = Set(Self.dayNames.indices.filter { text.contains(Self.dayNames[$0]) }.map { $0 + 1 })

        if let named = text.firstMatch(of: #/(\d{4})-(\d{2})-(\d{2})/#),
           var date = calendar.date(from: DateComponents(year: Int(named.1), month: Int(named.2), day: Int(named.3))) {
            // January, said in December, came with the year that's ending.
            if date < today, let next = calendar.date(byAdding: .year, value: 1, to: date), next >= today { date = next }
            (frequency, self.date) = (.once, date)
        } else if text.contains("tomorrow") {
            (frequency, date) = (.once, calendar.date(byAdding: .day, value: 1, to: today))
        } else if text.contains("today") || text.contains("tonight") {
            (frequency, date) = (.once, today)
        } else if text.hasPrefix("once"), let day = days.min() {
            let ahead = (day - calendar.component(.weekday, from: today) + 6) % 7 + 1
            (frequency, date) = (.once, calendar.date(byAdding: .day, value: ahead, to: today))
        } else if text.hasPrefix("monthly") {
            frequency = .monthly
            let number = text.replacing(#/\d{1,2}:\d{2}/#, with: "").firstMatch(of: #/\d{1,2}/#).flatMap { Int($0.0) }
            dayOfMonth = text.contains("last") ? 31 : number.flatMap { (1...31).contains($0) ? $0 : nil }
        } else if text.hasPrefix("weekdays") || days == [2, 3, 4, 5, 6] {
            frequency = .weekdays
        } else if text.hasPrefix("daily") || days.count == 7 {
            frequency = .daily
        } else if !days.isEmpty {
            (frequency, weekdays) = (.weekly, days)
        }
    }

    init() {}
}
