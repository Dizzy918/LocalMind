import Combine
import SwiftUI

/// Has the model sum a day up. Kept while the window's closed.
@Observable
final class DayBriefer {
    static let shared = DayBriefer()

    private(set) var text = ""
    private(set) var isWriting = false
    /// The day it's about.
    private(set) var day: Date?
    var failure: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func write(_ agenda: Agenda, on day: Date, aiManager: AIServiceManager) {
        stop()
        failure = nil
        text = ""
        self.day = day
        guard let prompt = agenda.briefing(on: day) else { return }
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        isWriting = true
        task = Task {
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service, messages: [ChatMessage(role: .user, content: prompt)],
                    systemPrompt: ProfileStore.currentBackground() + "\n\n---\n\n" + Agenda.instructions,
                    modelOverride: nil, parameters: aiManager.writingParameters(temperature: 0.4), tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        guard !Task.isCancelled else { return }
                        reply += $0
                        self.text = reply.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                )
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { isWriting = false }
        }
    }

    func stop() {
        task?.cancel()
        isWriting = false
    }

    func clear() {
        stop()
        text = ""
    }
}

/// The Today window: what's in the calendar, what's to be done, and the
/// steps of the plans that are due, a day at a time.
struct TodayView: View {
    static let windowID = "today"

    let dataStore: DataStore
    let aiManager: AIServiceManager
    let generationService: ChatGenerationService

    @State private var calendar = MacCalendar.shared
    @State private var briefer = DayBriefer.shared
    @State private var speaker = BookSpeaker()
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var entry = ""
    @State private var isConnecting = false
    @Environment(\.openWindow) private var openWindow

    private struct PlanStep: Identifiable {
        let plan: Plan
        let step: Plan.Step
        var id: UUID { step.id }
    }

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    private var steps: [PlanStep] {
        dataStore.plansForActiveProfile.flatMap { plan in
            plan.steps.filter { step in
                guard !step.isDone, let due = step.due else { return false }
                return Calendar.current.isDate(due, inSameDayAs: day) || (isToday && step.isLate())
            }
            .map { PlanStep(plan: plan, step: $0) }
        }
    }

    /// With the plans' steps among what's to be done.
    private var agenda: Agenda {
        var agenda = calendar.agenda
        agenda.tasks += steps.map { Agenda.Task(id: $0.id.uuidString, title: "\($0.step.title) (\($0.plan.goal))", due: $0.step.due) }
        return agenda
    }

    var body: some View {
        let events = calendar.agenda.events(on: day), tasks = calendar.agenda.tasks(on: day), steps = steps
        VStack(spacing: 0) {
            header(events: events.count, toDos: tasks.count + steps.count)
            Divider().overlay(AppTheme.Colors.divider)
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                    if let failure = calendar.failure ?? briefer.failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.statusWarning)
                    }
                    if !calendar.isConnected { connect }
                    if let about = briefer.day, Calendar.current.isDate(about, inSameDayAs: day), briefer.isWriting || !briefer.text.isEmpty { brief }
                    if !events.isEmpty { timeline(events) }
                    if !tasks.isEmpty || !steps.isEmpty { toDos(tasks, steps) }
                    if events.isEmpty, tasks.isEmpty, steps.isEmpty, calendar.isConnected {
                        ContentUnavailableView(isToday ? "Nothing on today" : "Nothing on that day", systemImage: "sun.max", description: Text("Add something below, or enjoy the free day."))
                            .frame(maxWidth: .infinity)
                    }
                    if isToday { ahead }
                }
                .padding(AppTheme.Spacing.lg)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            if calendar.isConnected {
                Divider().overlay(AppTheme.Colors.divider)
                quickEntry
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear { calendar.refresh() }
        .onDisappear { speaker.stop() }
        .onChange(of: day) { speaker.stop() }
        // Left open overnight, it showed yesterday as today.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            day = Calendar.current.startOfDay(for: Date())
            calendar.refresh()
        }
    }

    // MARK: - Top

    private func header(events: Int, toDos: Int) -> some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isToday ? "Today" : day.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 24, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide)) + summary(events, toDos))
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            Spacer(minLength: 0)
            HoverIconButton(systemName: "chevron.left", size: 13, helpText: "The day before") { move(-1) }
            if !isToday { Button("Today") { day = Calendar.current.startOfDay(for: Date()) }.controlSize(.small) }
            HoverIconButton(systemName: "chevron.right", size: 13, helpText: "The next day") { move(1) }
            Button("Brief Me", systemImage: "sparkles") { briefer.write(agenda, on: day, aiManager: aiManager) }
                .buttonStyle(.borderedProminent)
                .disabled(events + toDos == 0 || briefer.isWriting)
                .help("Your model sums the day up in a few sentences")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func summary(_ events: Int, _ toDos: Int) -> String {
        var parts: [String] = []
        if events > 0 { parts.append("\(events) event\(events == 1 ? "" : "s")") }
        if toDos > 0 { parts.append("\(toDos) to do") }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: ", ")
    }

    /// As far as the calendar was read.
    private func move(_ days: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: days, to: day), (-7...14).contains(Plan.days(from: Date(), to: next)) else { return }
        day = next
    }

    private var connect: some View {
        HStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: "calendar").font(.system(size: 28)).foregroundStyle(AppTheme.Colors.accentPrimary)
            VStack(alignment: .leading, spacing: 4) {
                Text("See your calendar and reminders here").font(AppTheme.Typography.headline)
                Text("And ask in any chat: “What do I have on Friday?” They’re read on this Mac and only go to the model you chose.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Connect") {
                isConnecting = true
                Task {
                    await calendar.connect()
                    isConnecting = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isConnecting)
        }
        .padding(AppTheme.Spacing.lg)
        .background(AppTheme.Colors.accentPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var brief: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if briefer.text.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Looking at the day…").foregroundStyle(AppTheme.Colors.textSecondary)
                }
            } else {
                Text(briefer.text)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                if briefer.isWriting {
                    Button("Stop") { briefer.stop() }.controlSize(.small)
                } else {
                    HoverIconButton(systemName: speaker.isSpeaking ? "stop.fill" : "speaker.wave.2", size: 12, helpText: speaker.isSpeaking ? "Stop reading aloud" : "Read aloud") {
                        speaker.isSpeaking ? speaker.stop() : speaker.start(briefer.text as NSString, from: 0)
                    }
                    HoverIconButton(systemName: "xmark", size: 12, helpText: "Close the briefing") {
                        speaker.stop()
                        briefer.clear()
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Colors.accentPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - The day

    private func timeline(_ events: [Agenda.Event]) -> some View {
        let clashing = Set(Agenda.clashes(among: events).flatMap { [$0.0.id, $0.1.id] })
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            title("Calendar")
            // The one that's on turns grey by itself.
            TimelineView(.everyMinute) { context in
                VStack(spacing: 6) {
                    ForEach(events) { event in
                        AgendaEventRow(event: event, now: context.date, isClashing: clashing.contains(event.id), prepare: { prepare(event) }, open: { calendar.open(event) })
                    }
                }
            }
        }
    }

    private func toDos(_ tasks: [Agenda.Task], _ steps: [PlanStep]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            title("To Do")
            ForEach(tasks) { task in
                AgendaTaskRow(title: task.title, about: about(task), isLate: isLate(task.due), open: nil) { calendar.finish(task) }
            }
            ForEach(steps) { item in
                AgendaTaskRow(title: item.step.title, about: item.plan.goal, isLate: item.step.isLate(), open: {
                    PlanMaker.shared.wanted = item.plan.id
                    openWindow(id: PlansView.windowID)
                }) {
                    guard var plan = dataStore.plans.first(where: { $0.id == item.plan.id }) else { return }
                    plan.setDone(true, step: item.step.id)
                    dataStore.savePlan(plan)
                }
            }
        }
    }

    private func isLate(_ due: Date?) -> Bool { due.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false }

    private func about(_ task: Agenda.Task) -> String {
        guard let due = task.due else { return task.list }
        let when = isLate(due) ? PlansView.day(due) : task.hasTime ? due.formatted(date: .omitted, time: .shortened) : ""
        return [when, task.list].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var ahead: some View {
        let days = Agenda.days(from: Date(), count: 8).dropFirst().compactMap { day -> (Date, [String])? in
            let names = calendar.agenda.events(on: day).map(\.title) + calendar.agenda.tasks(on: day).map(\.title)
            return names.isEmpty ? nil : (day, names)
        }
        if !days.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                title("Coming Up")
                ForEach(days, id: \.0) { day, names in
                    Button { self.day = day } label: {
                        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                            Text(PlansView.day(day)).foregroundStyle(AppTheme.Colors.textSecondary).frame(width: 96, alignment: .leading)
                            Text(names.joined(separator: ", ")).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(AppTheme.Typography.callout)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func title(_ words: String) -> some View {
        Text(words).font(AppTheme.Typography.caption).foregroundStyle(AppTheme.Colors.textTertiary)
    }

    // MARK: - Something new

    private var quickEntry: some View {
        let found = entry.isEmpty ? nil : MacCalendar.entry(from: entry, on: day)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "plus").foregroundStyle(AppTheme.Colors.textTertiary)
                TextField("Add", text: $entry, prompt: Text("Add: lunch with Ana tomorrow at 1pm, or buy milk"))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Add to the day")
                    .onSubmit {
                        guard let found else { return }
                        calendar.add(found)
                        entry = ""
                    }
            }
            if let found {
                Label(Self.said(found), systemImage: found.hasTime ? "calendar" : "checklist")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textSecondary)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private static func said(_ entry: QuickEntry) -> String {
        let day = PlansView.day(entry.date)
        guard entry.hasTime else { return "Reminder: \(entry.title), \(day). Return adds it." }
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        return "Event: \(entry.title), \(day), \(time). Return adds it."
    }

    private func prepare(_ event: Agenda.Event) {
        let chat = dataStore.newChat(asking: Agenda.question(about: event), title: event.title)
        dataStore.saveConversation(chat)
        FrontWindow.show(chat.id)
        generationService.start(conversationID: chat.id)
    }
}

private struct AgendaEventRow: View {
    let event: Agenda.Event
    let now: Date
    let isClashing: Bool
    let prepare: () -> Void
    let open: () -> Void
    @State private var isHovering = false

    private var isOver: Bool { event.end <= now }
    private var isOn: Bool { !event.isAllDay && event.start <= now && event.end > now }
    private var color: Color {
        event.color.count == 3 ? Color(.sRGB, red: event.color[0], green: event.color[1], blue: event.color[2]) : AppTheme.Colors.accentPrimary
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .trailing, spacing: 1) {
                if event.isAllDay {
                    Text("All day")
                } else {
                    Text(event.start.formatted(date: .omitted, time: .shortened)).fontWeight(.medium)
                    Text(event.end.formatted(date: .omitted, time: .shortened)).foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
            .font(AppTheme.Typography.captionSecondary)
            .monospacedDigit()
            .frame(width: 62, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.system(size: 14, weight: isOn ? .semibold : .regular))
                if !about.isEmpty {
                    Text(about).font(AppTheme.Typography.captionSecondary).foregroundStyle(AppTheme.Colors.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isClashing, !isOver {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(AppTheme.Colors.statusWarning).help("At the same time as something else")
                    .accessibilityLabel("At the same time as something else")
            }
            if let link = event.link, !isOver { Button("Join") { NSWorkspace.shared.open(link) }.controlSize(.small) }
            if !isOver { Button("Prepare", action: prepare).controlSize(.small).opacity(isHovering ? 1 : 0.55).help("Asks your model what to think of before it") }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(AppTheme.Spacing.sm)
        .background(isOn ? AppTheme.Colors.accentPrimary.opacity(0.08) : isHovering ? AppTheme.Colors.hover.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .opacity(isOver && !event.isAllDay ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Prepare for It", action: prepare)
            Button("Show in Calendar", action: open)
        }
    }

    private var about: String {
        [isOn ? "Now" : "", event.place, event.people.isEmpty ? "" : "with " + event.people.prefix(4).joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct AgendaTaskRow: View {
    let title: String
    let about: String
    let isLate: Bool
    let open: (() -> Void)?
    let finish: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
            Button(action: finish) { Image(systemName: "circle").font(.system(size: 17)).foregroundStyle(AppTheme.Colors.textTertiary) }
                .buttonStyle(.roomy)
                .accessibilityLabel("Not done: \(title)")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14))
                if !about.isEmpty {
                    Text(about).font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(isLate ? AppTheme.Colors.statusWarning : AppTheme.Colors.textSecondary)
                }
            }
            Spacer(minLength: 0)
            if let open { HoverIconButton(systemName: "flag.checkered", size: 12, helpText: "Show the plan", action: open) }
        }
    }
}

/// In Settings, to have chats know of the calendar or not.
struct CalendarSwitch: View {
    @State private var calendar = MacCalendar.shared

    var body: some View {
        Toggle("Answer from my Calendar and Reminders", isOn: Binding { calendar.isConnected } set: { isOn in
            if isOn { Task { await calendar.connect() } } else { calendar.disconnect() }
        })
        if let failure = calendar.failure { Text(failure).font(.caption).foregroundStyle(AppTheme.Colors.statusWarning) }
    }
}

/// File → Today…
struct TodayButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Today…") { openWindow(id: TodayView.windowID) }
            .keyboardShortcut("y", modifiers: [.command, .option])
    }
}
