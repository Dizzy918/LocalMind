import Foundation

/// A goal, step by step, each with a day to have it done by. In a chat a plan
/// was a list to scroll back to: nothing to tick off, dates that a model had
/// counted wrong, and no way to shift them once something took longer.
nonisolated struct Plan: Codable, Identifiable, Equatable, Sendable {
    struct Step: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var title: String
        /// How long it takes, by the model's guess.
        var days: Int
        var due: Date?
        var doneAt: Date?
        var parts: [Part] = []

        var isDone: Bool { doneAt != nil }

        func isLate(now: Date = Date(), calendar: Calendar = .current) -> Bool {
            guard !isDone, let due else { return false }
            return calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
        }
    }

    struct Part: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var title: String
        var isDone = false
    }

    var id = UUID()
    var profileID: UUID?
    var goal: String
    /// What the model was told besides.
    var about = ""
    /// The day it all has to be done.
    var by: Date?
    var steps: [Step]
    var createdAt = Date()

    /// The first that isn't done.
    var next: Step? { steps.first { !$0.isDone } }
    var doneCount: Int { steps.count(where: \.isDone) }

    /// Parts done count for something too.
    var progress: Double {
        guard !steps.isEmpty else { return 0 }
        return steps.reduce(0) { sum, step in
            sum + (step.isDone ? 1 : step.parts.isEmpty ? 0 : Double(step.parts.count(where: \.isDone)) / Double(step.parts.count + 1))
        } / Double(steps.count)
    }

    func isLate(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        steps.contains { $0.isLate(now: now, calendar: calendar) }
    }

    /// Whether what's left can't be done by the day it has to be.
    func isTight(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let by else { return false }
        let left = steps.filter { !$0.isDone }.reduce(0) { $0 + max(1, $1.days) }
        return left > 0 && left > Self.days(from: now, to: by, calendar) + 1
    }

    /// Gives what's left its days, from `now` to the end: as long as each
    /// takes, or stretched and squeezed to fit until the day it's due.
    mutating func schedule(from now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let open = steps.indices.filter { !steps[$0].isDone }
        let total = open.reduce(0) { $0 + max(1, steps[$1].days) }
        guard total > 0 else { return }
        let room = by.map { max(0, Self.days(from: today, to: $0, calendar)) }
        var passed = 0
        for index in open {
            passed += max(1, steps[index].days)
            let day = room.map { Int((Double(passed) / Double(total) * Double($0)).rounded()) } ?? passed - 1
            steps[index].due = calendar.date(byAdding: .day, value: day, to: today)
        }
    }

    static func days(from: Date, to: Date, _ calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day ?? 0
    }

    mutating func setDone(_ isDone: Bool, step id: UUID, now: Date = Date()) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].doneAt = isDone ? now : nil
        if isDone { for part in steps[index].parts.indices { steps[index].parts[part].isDone = true } }
    }

    /// Markdown, with boxes to tick.
    func checklist(day: (Date) -> String) -> String {
        var lines = ["# \(goal)", ""]
        for step in steps {
            lines.append("- [\(step.isDone ? "x" : " ")] \(step.title)" + (step.isDone ? "" : step.due.map { " (by \(day($0)))" } ?? ""))
            lines += step.parts.map { "  - [\($0.isDone ? "x" : " ")] \($0.title)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - With a model

    static let instructions = "You make plans that a person can carry out. You reply with the list you're asked for and nothing else."

    static func prompt(goal: String, about: String, by: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        var lines = ["Make a plan for this goal, in 5 to 12 steps:\n\(goal)"]
        if !about.isEmpty { lines.append("What else to know:\n\(about)") }
        if let by {
            let days = max(1, days(from: now, to: by, calendar) + 1)
            lines.append("It has to be done in \(days) day\(days == 1 ? "" : "s"), so plan no more than fits.")
        }
        lines.append("""
        Write each step on a line of its own, with | and the number of days it takes after it, like this:
        Compare three offers | 2

        - Each step is something to do, starts with what to do, and is under 12 words
        - In the order they have to be done, the first one small enough to begin today
        - In the language of the goal
        - No numbering, no headings, no dates, no other text
        """)
        return lines.joined(separator: "\n\n")
    }

    static func breakdown(of step: Step, in plan: Plan) -> String {
        """
        Someone has this goal: \(plan.goal)
        \(plan.about.isEmpty ? "" : "What else to know: \(plan.about)\n")The step they're at: \(step.title)

        Break this one step down into 3 to 6 smaller ones that each take an hour or less. \
        Each on a line of its own, under 12 words, in the language of the goal. No numbering, no headings, no other text.
        """
    }

    func question(about step: Step) -> String {
        let done = steps.filter(\.isDone).map { "- \($0.title)" }.joined(separator: "\n")
        return "I'm working on this goal: \(goal)\n"
            + (about.isEmpty ? "" : "\(about)\n")
            + (done.isEmpty ? "" : "\nDone so far:\n\(done)\n")
            + "\nNow I have to do this: \(step.title)\n\nHelp me with it. Tell me how to go about it, and what to watch out for."
    }

    private static let mark = try! NSRegularExpression(pattern: #"^(?:[-*•+–]\s+|(?:step\s+)?\d{1,2}[.):]\s*|#{1,6}\s+)?(?:\[[ xX]?\]\s*)?"#, options: .caseInsensitive)
    private static let length = try! NSRegularExpression(pattern: #"(\d{1,3})(?:\s*[-–]\s*(\d{1,3}))?\s*(\p{L}*)"#)

    /// The steps in a reply, also one that's still coming in: with numbers,
    /// bold words or as a table, as small models write them all the same.
    static func read(_ reply: String) -> [Step] {
        let lines = reply.strippingThinkBlocks.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let hasLengths = lines.contains { $0.contains("|") }
        return lines.compactMap { line -> Step? in
            guard !line.isEmpty, !line.hasPrefix("```"), line.contains("|") == hasLengths else { return nil }
            var cells = line.split(separator: "|", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var days = 1
            if hasLengths {
                guard cells.count > 1, let last = cells.popLast(), let found = self.days(in: last) else { return nil }
                days = found
                // A column for the number of the step.
                if cells.count > 1, Int(cells[0]) != nil { cells.removeFirst() }
            }
            guard let title = cells.first.map(plain), !title.isEmpty, hasLengths || !title.hasSuffix(":") else { return nil }
            return Step(title: title, days: days)
        }
    }

    static func readParts(_ reply: String) -> [Part] {
        reply.strippingThinkBlocks.components(separatedBy: .newlines).map(plain)
            .filter { !$0.isEmpty && !$0.hasSuffix(":") && !$0.hasPrefix("```") }
            .prefix(8).map { Part(title: $0) }
    }

    /// "3", "3 days", "2 weeks", "1-2 days".
    private static func days(in text: String) -> Int? {
        guard let match = length.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
        guard let number = Int(group(2) ?? group(1) ?? "") else { return nil }
        let unit = (group(3) ?? "").lowercased()
        let size = ["week", "woche", "semaine", "semana", "settiman", "седмиц", "недел", "нед"].contains(where: unit.hasPrefix) ? 7
            : ["month", "monat", "mois", "mes", "mês", "месец", "месяц"].contains(where: unit.hasPrefix) ? 30 : 1
        return min(max(1, number * size), 365)
    }

    private static func plain(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        if let match = mark.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) {
            text.removeSubrange(range)
        }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
        return text
    }
}
