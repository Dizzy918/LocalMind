import AppKit
import EventKit

/// Reads the Calendar and Reminders apps, once it's allowed to, and writes
/// what's typed or ticked in the Today window.
@Observable
final class MacCalendar {
    static let shared = MacCalendar()
    /// Chosen in the Today window or in Settings; it can be switched off
    /// again without a trip to System Settings.
    static let settingsKey = "usesMacCalendar"

    /// From a week ago to two weeks ahead.
    private(set) var agenda = Agenda()
    private(set) var isConnected = false
    var failure: String?

    @ObservationIgnored private var store = EKEventStore()
    @ObservationIgnored private var loading: Task<Void, Never>?

    private struct NotAllowed: LocalizedError {
        var errorDescription: String? { "LocalMind may not see your calendar. Allow it in System Settings → Privacy & Security → Calendars." }
    }

    private static var isPretending: Bool {
        #if DEBUG
        // UI tests can't answer macOS's question.
        UserDefaults.standard.bool(forKey: "uitestCalendar")
        #else
        false
        #endif
    }

    private nonisolated static var mayRead: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    private nonisolated static var mayReadReminders: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    private init() {
        isConnected = UserDefaults.standard.bool(forKey: Self.settingsKey) && (Self.mayRead || Self.isPretending)
        for name in [Notification.Name.EKEventStoreChanged, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    /// Asks macOS the first time.
    func connect() async {
        failure = nil
        do {
            if !Self.isPretending {
                guard try await store.requestFullAccessToEvents() else { throw NotAllowed() }
                // The calendar is of use without them.
                _ = try? await store.requestFullAccessToReminders()
                // One made before it was allowed to sees nothing.
                store = EKEventStore()
            }
            UserDefaults.standard.set(true, forKey: Self.settingsKey)
            isConnected = true
            refresh()
        } catch {
            failure = error.localizedDescription
        }
    }

    func disconnect() {
        UserDefaults.standard.set(false, forKey: Self.settingsKey)
        isConnected = false
        agenda = Agenda()
    }

    func refresh() {
        guard isConnected else { return }
        loading?.cancel()
        loading = Task {
            let found = await Self.read(daysBack: 7, ahead: 15)
            if !Task.isCancelled, isConnected { agenda = found }
        }
    }

    /// Everything near enough to be asked about, for a chat.
    static func wholeAgenda() async -> Agenda? {
        guard shared.isConnected else { return nil }
        return await read(daysBack: 400, ahead: 800)
    }

    @concurrent
    private nonisolated static func read(daysBack: Int, ahead: Int) async -> Agenda {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let from = calendar.date(byAdding: .day, value: -daysBack, to: today), let to = calendar.date(byAdding: .day, value: ahead, to: today) else { return Agenda() }
        if await isPretending { return pretended(today: today) }
        let store = EKEventStore()
        var agenda = Agenda()
        if mayRead {
            agenda.events = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)).compactMap(event)
        }
        if mayReadReminders {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: to, calendars: nil)
            agenda.tasks = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { continuation.resume(returning: ($0 ?? []).compactMap(task)) }
            }
        }
        return agenda
    }

    private nonisolated static func event(_ event: EKEvent) -> Agenda.Event? {
        // One that was turned down or called off isn't on.
        guard event.status != .canceled, let start = event.startDate, let end = event.endDate,
              event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true else { return nil }
        let color = event.calendar?.cgColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
        let place = event.location ?? "", notes = event.notes ?? ""
        return Agenda.Event(
            key: event.eventIdentifier ?? event.calendarItemIdentifier, title: event.title ?? "Untitled", start: start, end: end, isAllDay: event.isAllDay,
            place: place.hasPrefix("http") ? "" : place,
            people: (event.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType != .room }.compactMap(\.name),
            notes: notes, link: Agenda.call(in: [event.url?.absoluteString ?? "", place, notes]), calendar: event.calendar?.title ?? "",
            color: color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent].map(Double.init) } ?? []
        )
    }

    private nonisolated static func task(_ reminder: EKReminder) -> Agenda.Task? {
        guard let parts = reminder.dueDateComponents, let due = Calendar.current.date(from: parts) else { return nil }
        return Agenda.Task(id: reminder.calendarItemIdentifier, title: reminder.title ?? "Untitled", due: due, hasTime: parts.hour != nil, list: reminder.calendar?.title ?? "")
    }

    // MARK: - Writing

    func finish(_ task: Agenda.Task) {
        failure = nil
        agenda.tasks.removeAll { $0.id == task.id }
        guard !Self.isPretending else { return }
        do {
            guard let reminder = store.calendarItem(withIdentifier: task.id) as? EKReminder else { return refresh() }
            reminder.isCompleted = true
            try store.save(reminder, commit: true)
        } catch {
            failure = error.localizedDescription
            refresh()
        }
    }

    /// An event with a time, a reminder without.
    func add(_ entry: QuickEntry) {
        failure = nil
        if Self.isPretending {
            if entry.hasTime {
                agenda.events.append(.init(key: entry.title, title: entry.title, start: entry.date, end: entry.date.addingTimeInterval(entry.length), color: [0.2, 0.5, 0.9]))
            } else {
                agenda.tasks.append(.init(id: entry.title, title: entry.title, due: entry.date))
            }
            return
        }
        do {
            if entry.hasTime {
                let event = EKEvent(eventStore: store)
                event.title = entry.title
                event.startDate = entry.date
                event.endDate = entry.date.addingTimeInterval(entry.length)
                event.calendar = store.defaultCalendarForNewEvents
                try store.save(event, span: .thisEvent, commit: true)
            } else {
                let reminder = EKReminder(eventStore: store)
                reminder.title = entry.title
                reminder.calendar = store.defaultCalendarForNewReminders()
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: entry.date)
                try store.save(reminder, commit: true)
            }
            refresh()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// What's typed, once it says when. nil until then.
    nonisolated static func entry(from text: String, on day: Date, calendar: Calendar = .current) -> QuickEntry? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              var date = match.date, let range = Range(match.range, in: text) else {
            let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.count > 1 ? QuickEntry(title: title.prefix(1).uppercased() + title.dropFirst(), date: calendar.startOfDay(for: day), hasTime: false) : nil
        }
        let said = text[range].lowercased()
        let hasTime = said.range(of: #"\d[:.h]\d\d|\d\s*(am|pm|a\.m|p\.m|uhr|ч)|\bat \d|noon|midnight"#, options: .regularExpression) != nil
        let title = QuickEntry.title(of: text, without: range)
        guard title.count > 1 else { return nil }
        // "at 5pm" alone means 5pm on the day that's shown.
        let hasDay = said.range(of: #"^(at |from |um |à )?[\d:.\s]+(am|pm|a\.m\.?|p\.m\.?|uhr|h|ч\.?)?([\s\-–to]+[\d:.\s]+(am|pm)?)?$"#, options: .regularExpression) == nil
        if hasTime, !hasDay {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            date = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? date
        }
        return QuickEntry(title: title, date: hasTime ? date : calendar.startOfDay(for: date), hasTime: hasTime, length: match.duration > 0 ? match.duration : 3_600)
    }

    func open(_ event: Agenda.Event) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        // Its own link to a day: seconds since 2001.
        if let url = URL(string: "calshow:\(Int(event.start.timeIntervalSinceReferenceDate))"), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private nonisolated static func pretended(today: Date) -> Agenda {
        func at(_ day: Double, _ hour: Double) -> Date { today.addingTimeInterval((day * 24 + hour) * 3_600) }
        return Agenda(
            events: [
                .init(key: "0", title: "Ana’s birthday", start: at(0, 0), end: at(1, 0), isAllDay: true, color: [0.9, 0.5, 0.2]),
                .init(key: "1", title: "Team standup", start: at(0, 9.5), end: at(0, 10), people: ["Ana Petrova", "Boris"], notes: "https://meet.google.com/abc", link: URL(string: "https://meet.google.com/abc"), color: [0.2, 0.5, 0.9]),
                .init(key: "2", title: "Dentist", start: at(0, 14), end: at(0, 14.75), place: "Vitosha 10", color: [0.2, 0.7, 0.4]),
                .init(key: "3", title: "Call with the bank", start: at(0, 14.5), end: at(0, 15), color: [0.2, 0.5, 0.9]),
                .init(key: "4", title: "Flight to Vienna", start: at(2, 7), end: at(2, 8.5), place: "Terminal 2", color: [0.2, 0.5, 0.9])
            ],
            tasks: [
                .init(id: "a", title: "Pay the rent", due: at(-1, 0), list: "Home"),
                .init(id: "b", title: "Buy a present for Ana", due: at(0, 0), list: "Home"),
                .init(id: "c", title: "Pack for Vienna", due: at(1, 0), list: "Home")
            ]
        )
    }
}
