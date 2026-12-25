import EventKit
import SwiftUI

extension EnvironmentValues {
    /// Shows what there is to do in an answer, to put in Reminders.
    @Entry var showToDos: ((_ answer: String) -> Void)?
}

nonisolated enum ToDoDates {
    /// The day, and the time if it's said, that `text` names. nil for one
    /// that has passed: "as agreed on 5 May" isn't when it's due.
    static func due(in text: String, now: Date = Date()) -> DateComponents? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).first,
              let date = match.date, let range = Range(match.range, in: text) else { return nil }
        let calendar = Calendar.current
        guard date >= calendar.startOfDay(for: now) else { return nil }
        // Without a time the detector says noon, and "24.12.2026" has no
        // time though it looks like one.
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let noon = #"\b12\s*(am|pm|a\.m|p\.m|uhr|ч|h)|\b12[:.]00|noon"#
        let any = #"\d[:.h]\d\d|\d\s*(am|pm|a\.m|p\.m|uhr|ч)"#
        let hasTime = text[range].lowercased()
            .range(of: time.hour == 12 && time.minute == 0 ? noon : any, options: .regularExpression) != nil
        return calendar.dateComponents(hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: date)
    }

    /// The day `days` from now.
    static func day(in days: Int, now: Date = Date()) -> DateComponents {
        let calendar = Calendar.current
        return calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: days, to: now) ?? now)
    }
}

/// The Reminders app. Tests, which may not ask for it, swap it out.
struct RemindersApp {
    struct List: Identifiable, Hashable { let id: String, name: String }

    var lists: () async throws -> [List]
    var add: (_ toDos: [ToDo], _ list: String?) throws -> Void

    struct NotAllowed: LocalizedError {
        var errorDescription: String? {
            "LocalMind may not use Reminders. Allow it in System Settings → Privacy & Security → Reminders."
        }
    }

    static let system: RemindersApp = {
        #if DEBUG
        // UI tests can't answer macOS's question.
        if UserDefaults.standard.bool(forKey: "uitestReminders") {
            return RemindersApp(lists: { [List(id: "1", name: "Home"), List(id: "2", name: "Work")] }, add: { _, _ in })
        }
        #endif
        let store = EKEventStore()
        return RemindersApp(
            lists: {
                guard try await store.requestFullAccessToReminders() else { throw NotAllowed() }
                let own = store.defaultCalendarForNewReminders()?.calendarIdentifier
                return store.calendars(for: .reminder).filter(\.allowsContentModifications)
                    .sorted { $0.calendarIdentifier == own && $1.calendarIdentifier != own }
                    .map { List(id: $0.calendarIdentifier, name: $0.title) }
            },
            add: { toDos, list in
                guard let calendar = list.flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewReminders() else {
                    throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Reminders has no list to put them in. Make one in the Reminders app first."])
                }
                // Without this, what was saved before one that failed was added
                // too when it was tried again, and stood there twice.
                defer { store.reset() }
                for toDo in toDos {
                    let reminder = EKReminder(eventStore: store)
                    reminder.title = toDo.title
                    reminder.calendar = calendar
                    reminder.dueDateComponents = toDo.due
                    // One with a time says so when it comes.
                    if toDo.due?.hour != nil, let date = toDo.due.flatMap(Calendar.current.date(from:)) {
                        reminder.addAlarm(EKAlarm(absoluteDate: date))
                    }
                    try store.save(reminder, commit: false)
                }
                try store.commit()
            }
        )
    }()
}

struct ToDosReceiver: ViewModifier {
    private struct Shown: Identifiable {
        let id = UUID()
        let toDos: [ToDo]
    }
    @State private var shown: Shown?

    init() {}

    func body(content: Content) -> some View {
        content
            .environment(\.showToDos) { answer in
                var found = ToDoList.find(in: answer)
                for index in found.indices { found[index].due = ToDoDates.due(in: found[index].title) }
                if found.isEmpty { found = [ToDo(title: ConversationExport.title(ofAnswer: answer))] }
                shown = Shown(toDos: found)
            }
            .sheet(item: $shown) { shown in
                ToDosView(toDos: shown.toDos) { self.shown = nil }
            }
    }
}

struct ToDosView: View {
    @State var toDos: [ToDo]
    var reminders = RemindersApp.system
    let close: () -> Void

    @State private var lists: [RemindersApp.List] = []
    @State private var list: String?
    /// The one chosen last is likely wanted again.
    @AppStorage("remindersList") private var lastList = ""
    @State private var failure: String?
    @State private var addedCount: Int?

    private var wanted: [ToDo] {
        toDos.filter { $0.isWanted && !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Add to Reminders").font(AppTheme.Typography.title)
                Spacer()
                if lists.count > 1, addedCount == nil {
                    Picker("List", selection: $list) {
                        ForEach(lists) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .fixedSize()
                }
            }
            .padding(AppTheme.Spacing.lg)
            Divider().overlay(AppTheme.Colors.divider)
            if let addedCount {
                ContentUnavailableView {
                    Label("\(addedCount) reminder\(addedCount == 1 ? "" : "s") added", systemImage: "checkmark.circle")
                } actions: {
                    Button("Open Reminders") {
                        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
                            NSWorkspace.shared.open(app)
                        }
                        close()
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: AppTheme.Spacing.sm) {
                        ForEach($toDos) { ToDoRow(toDo: $0) }
                    }
                    .padding(AppTheme.Spacing.lg)
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppTheme.Spacing.lg)
            }
            HStack {
                Spacer()
                Button(addedCount == nil ? "Cancel" : "Done", action: close).keyboardShortcut(.cancelAction)
                if addedCount == nil {
                    Button("Add \(wanted.count) Reminder\(wanted.count == 1 ? "" : "s")", action: add)
                        .keyboardShortcut(.defaultAction)
                        .disabled(wanted.isEmpty)
                }
            }
            .padding(AppTheme.Spacing.lg)
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .frame(width: 560, height: 440)
        .background(AppTheme.Colors.backgroundPrimary)
        .task {
            // Asked as the sheet opens, to offer the lists there are.
            do {
                lists = try await reminders.lists()
                list = lists.first { $0.id == lastList }?.id ?? lists.first?.id
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func add() {
        let wanted = wanted
        Task {
            do {
                // Allowed meanwhile, or asked again.
                if lists.isEmpty { lists = try await reminders.lists() }
                try reminders.add(wanted, list ?? lists.first?.id)
                failure = nil
                if let list { lastList = list }
                addedCount = wanted.count
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct ToDoRow: View {
    @Binding var toDo: ToDo

    /// With the year unless it's this one, and the time if there is one.
    private func style(for due: Date) -> Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.weekday().day().month()
        if !Calendar.current.isDate(due, equalTo: Date(), toGranularity: .year) { style = style.year() }
        return toDo.due?.hour == nil ? style : style.hour().minute()
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Toggle("Add it", isOn: $toDo.isWanted).labelsHidden().toggleStyle(.checkbox)
            TextField("To do", text: $toDo.title, axis: .vertical).textFieldStyle(.plain)
            if let due = toDo.due.flatMap(Calendar.current.date(from:)) {
                Button {
                    toDo.due = nil
                } label: {
                    Label(due.formatted(style(for: due)), systemImage: "calendar")
                }
                .buttonStyle(.roomy)
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .help("Take the date off")
            } else {
                Menu {
                    Button("Today") { toDo.due = ToDoDates.day(in: 0) }
                    Button("Tomorrow") { toDo.due = ToDoDates.day(in: 1) }
                    Button("In a Week") { toDo.due = ToDoDates.day(in: 7) }
                } label: {
                    Image(systemName: "calendar.badge.plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .tint(AppTheme.Colors.textTertiary)
                .help("When it's due")
                .accessibilityLabel("Give it a date")
            }
        }
        .opacity(toDo.isWanted ? 1 : 0.5)
        .padding(AppTheme.Spacing.sm)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.Colors.backgroundSecondary))
    }
}
