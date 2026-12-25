//
//  AutomationsSettingsView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI

/// An automation made from a chat's message, on its way to the editor in
/// Settings.
@Observable
final class AutomationDraft {
    static let shared = AutomationDraft()
    var run: ScheduledRun?
}

/// Settings tab for scheduled runs — prompts that fire on a timetable and
/// deliver their answer as an unread conversation.
struct AutomationsSettingsView: View {
    let scheduleService: ScheduleService
    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var editingRun: ScheduledRun?
    @State private var isCreating = false
    /// One to start from, open to be changed.
    @State private var starter: ScheduledRun?
    @State private var runPendingDeletion: ScheduledRun?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automations")
                        .font(AppTheme.Typography.title2)
                    Text("Prompts that run on a schedule, or for every file that comes into a folder, while LocalMind is open (it lives in your menu bar, so that's most of the time). Results arrive as unread conversations.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    isCreating = true
                } label: {
                    Label("New Automation", systemImage: "plus")
                }
            }

            if scheduleService.visibleRuns.isEmpty {
                VStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "clock.badge")
                        .accessibilityHidden(true)
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("Try: \"Summarize anything new in my documents\" every morning at 9, or name a news site\u{2019}s address or feed to have it summed up.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppTheme.Spacing.xl)
                starters
            } else {
                List {
                    ForEach(scheduleService.visibleRuns) { run in
                        runRow(run)
                    }
                }
                .listStyle(.bordered)
                OpenAtLoginToggle()
            }
        }
        .padding(AppTheme.Spacing.xl)
        // Anchor to the top — see the note in CustomToolSettingsView.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            "Delete \"\(runPendingDeletion?.name ?? "automation")\"?",
            isPresented: Binding(
                get: { runPendingDeletion != nil },
                set: { if !$0 { runPendingDeletion = nil } }
            ),
            presenting: runPendingDeletion
        ) { run in
            Button("Delete", role: .destructive) { scheduleService.delete(run) }
        } message: { _ in
            Text("It stops running. Chats it already made are kept.")
        }
        .sheet(isPresented: $isCreating) {
            editorForNew(from: nil) { isCreating = false }
        }
        .onChange(of: AutomationDraft.shared.run?.id, initial: true) {
            guard let draft = AutomationDraft.shared.run else { return }
            AutomationDraft.shared.run = nil
            starter = draft
        }
        .sheet(item: $starter) { starter in
            editorForNew(from: starter) { self.starter = nil }
        }
        .sheet(item: $editingRun) { run in
            ScheduledRunEditorView(
                run: run,
                dataStore: dataStore,
                onSave: { updated in
                    scheduleService.save(updated)
                    editingRun = nil
                },
                onCancel: { editingRun = nil }
            )
        }
    }

    private func editorForNew(from starter: ScheduledRun?, close: @escaping () -> Void) -> some View {
        ScheduledRunEditorView(
            run: nil,
            starter: starter,
            dataStore: dataStore,
            aiManager: aiManager,
            onSave: { run in
                scheduleService.save(run)
                // Its answers arrive while the person is elsewhere: ask
                // now, while they're here, not when it first fires.
                NotificationPermission.ask()
                close()
            },
            onCancel: close
        )
    }

    /// Shown while there are none.
    private var starters: some View {
        StarterList(starters: ScheduledRun.starters, name: \.name) { run in
            "\(Self.whenLabel(run))\(run.pagesToRead.isEmpty ? "" : " · reads \(run.pagesToRead.map(PageAddresses.name).joined(separator: ", "))")"
        } setUp: {
            starter = $0
        }
    }

    /// "9:00 AM · Every day", or "When a file arrives in Downloads".
    private static func whenLabel(_ run: ScheduledRun) -> String {
        if let folder = run.folderURL {
            return "When a file arrives in \(folder.lastPathComponent)" + (run.fileNames.map { " named \($0)" } ?? "")
        }
        return "\(timeLabel(hour: run.hour, minute: run.minute)) · \(run.frequencyDescription)"
    }

    /// The time of day as the Mac shows it, 9:00 AM or 09:00, like the "next"
    /// time beside it.
    private static func timeLabel(hour: Int, minute: Int) -> String {
        guard let time = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) else {
            return String(format: "%02d:%02d", hour, minute)
        }
        return time.formatted(date: .omitted, time: .shortened)
    }

    /// "today 09:00", "tomorrow 09:00", "Mon 09:00", or "5 Jan 09:00" once
    /// the weekday alone could mean another week.
    private static func nextRunLabel(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today \(time)" }
        if calendar.isDateInTomorrow(date) { return "tomorrow \(time)" }
        let today = calendar.startOfDay(for: Date())
        guard let nextWeek = calendar.date(byAdding: .day, value: 7, to: today), date < nextWeek else {
            return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
        }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    private func runRow(_ run: ScheduledRun) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Toggle("", isOn: Binding(
                get: { run.enabled },
                set: { enabled in
                    var updated = run
                    updated.enabled = enabled
                    scheduleService.save(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .accessibilityLabel("Run \(run.name) on schedule")
            .disabled(run.isOver)
            .help(run.isOver ? "It ran once and is done. Edit it to run on another day." : "")

            VStack(alignment: .leading, spacing: 2) {
                Text(run.name)
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(Self.whenLabel(run))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    if let pipeline = dataStore.pipelines.first(where: { $0.id == run.pipelineID }) {
                        Text("\(pipeline.emoji) \(pipeline.name)")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    } else if let agent = dataStore.agent(withID: run.agentID) {
                        Text("\(agent.emoji) \(agent.name)")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    if let project = dataStore.project(withID: run.projectID) {
                        Text("in \(project.name)")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .lineLimit(1)
                    }
                    if let last = run.lastRunDate {
                        Text("last ran \(last.formatted(.relative(presentation: .named)))")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    if let next = ScheduleService.nextRun(run, after: Date(), calendar: .current) {
                        Text(next <= Date() ? "due now" : "next \(Self.nextRunLabel(next))")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                }
                if let problem = scheduleService.folderProblems[run.id] {
                    Text(problem)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.accentOrange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            // Run now showed nothing here: its answer was in the chat
            // window behind, to be looked for.
            if scheduleService.isAnswering(run) {
                ProgressView()
                    .controlSize(.small)
                    .help("Writing its answer")
                    .accessibilityLabel("Writing its answer")
            }
            if let chat = scheduleService.lastChat(of: run) {
                Button("Last answer") { FrontWindow.show(chat.id) }
                    .accessibilityLabel("Last answer of \(run.name)")
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .help("Open the chat with its newest answer")
            }
            Button("Run now") { scheduleService.runNow(run) }
            .accessibilityLabel("Run now: \(run.name)")
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Colors.accentPrimary)
            .disabled(!scheduleService.canRunNow)
            .help(scheduleService.canRunNow
                  ? run.folder != nil ? "Run it now for the file that came last — the answer arrives as an unread chat"
                  : "Run it once now — the answer arrives as an unread chat; the schedule is unchanged"
                  : "Connect a model backend first")
            Button("Edit") { editingRun = run }
                .accessibilityLabel("Edit \(run.name)")
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            Button("Delete", role: .destructive) { runPendingDeletion = run }
                .accessibilityLabel("Delete \(run.name)")
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.Colors.accentRed)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Editor

struct ScheduledRunEditorView: View {
    let dataStore: DataStore
    /// To make a new one from a sentence.
    var aiManager: AIServiceManager?
    let onSave: (ScheduledRun) -> Void
    let onCancel: () -> Void

    private let existing: ScheduledRun?

    @State private var name: String
    @State private var prompt: String
    @State private var agentID: UUID?
    /// Answers instead of the agent.
    @State private var pipelineID: UUID?
    @State private var projectID: UUID?
    @State private var time: Date
    @State private var frequency: ScheduledRun.Frequency
    @State private var weekdays: Set<Int>
    @State private var dayOfMonth: Int
    @State private var onDate: Date
    @State private var archivesRead: Bool
    @State private var readsPages: Bool
    /// Whether it's started by files, and by which: nil until one's chosen.
    @State private var isForFiles: Bool
    @State private var folder: String?
    @State private var fileNames: String
    /// Where its answers are saved too, and as what.
    @State private var savesTo: String?
    @State private var savesAs: String

    init(
        run: ScheduledRun?,
        starter: ScheduledRun? = nil,
        dataStore: DataStore,
        aiManager: AIServiceManager? = nil,
        onSave: @escaping (ScheduledRun) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.existing = run
        let run = run ?? starter
        self.dataStore = dataStore
        self.aiManager = aiManager
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: run?.name ?? "")
        _prompt = State(initialValue: run?.prompt ?? "")
        // A deleted agent would leave the picker blank; show what will
        // actually answer, the default assistant.
        _agentID = State(initialValue: run?.agentID.flatMap { id in
            dataStore.agents.contains { $0.id == id } ? id : nil
        })
        _pipelineID = State(initialValue: run?.pipelineID.flatMap { id in
            dataStore.pipelines.contains { $0.id == id } ? id : nil
        })
        _projectID = State(initialValue: run?.projectID.flatMap { id in
            dataStore.projectsForActiveProfile.contains { $0.id == id } ? id : nil
        })
        // On today's date: hour and minute alone make a date in year 1, when
        // time zones were local mean time, offset by odd minutes and seconds.
        _time = State(initialValue: Calendar.current.date(
            bySettingHour: run?.hour ?? 9, minute: run?.minute ?? 0, second: 0, of: Date()
        ) ?? Date())
        _frequency = State(initialValue: run?.frequency ?? .daily)
        _weekdays = State(initialValue: run?.weeklyDays ?? [2]) // Monday
        _dayOfMonth = State(initialValue: run?.monthlyDay ?? 1)
        _onDate = State(initialValue: run?.onDate ?? Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        // One already naming pages wasn't made to read them.
        _readsPages = State(initialValue: run?.readsPages ?? PageAddresses.find(in: run?.prompt ?? "").isEmpty)
        _isForFiles = State(initialValue: run?.folder != nil)
        _folder = State(initialValue: run?.folder.flatMap { $0.isEmpty ? nil : $0 })
        _fileNames = State(initialValue: run?.fileNames ?? "")
        _savesTo = State(initialValue: run?.savesTo)
        _savesAs = State(initialValue: run?.savesAs ?? "docx")
        _archivesRead = State(initialValue: run.map { $0.archivesRead == true } ?? true)
    }

    /// Weekday menu options in Calendar numbering (1 = Sunday … 7 = Saturday),
    /// using the system's localized standalone names, from the day this Mac's
    /// week starts on. It always began with Sunday.
    static func weekdayNames(calendar: Calendar) -> [(number: Int, name: String)] {
        let symbols = calendar.standaloneWeekdaySymbols
        return (0..<symbols.count).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % symbols.count + 1
            return (number, symbols[number - 1])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            Text(existing == nil ? "New Automation" : "Edit Automation")
                .font(AppTheme.Typography.title2)

            if existing == nil, let aiManager {
                WishField(
                    aiManager: aiManager, label: "The automation in a sentence",
                    example: "Say it in a sentence: every weekday at 8, sum up bbc.com/news",
                    button: "Fill In", help: "Your model fills in the fields below from it. Check them before you save.",
                    instructions: AutomationWish.system, question: { AutomationWish.question($0) },
                    receive: { reply, isAll in isAll ? fillIn(from: AutomationWish(reading: reply)) : nil }
                )
            }

            Form {
                // The hint was the field's label, too long for the sheet: it
                // pushed Cancel and the repeat choices off its edges.
                TextField("Name", text: $name, prompt: Text("Taken from the prompt if left empty"))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Prompt to run — {{date}} and {{time}} fill in when it runs")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    TextEditor(text: $prompt)
                        .accessibilityLabel("Prompt to run")
                        .font(.system(size: 12))
                        .frame(height: 90)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(AppTheme.Colors.divider, lineWidth: 1)
                        )
                }

                // Nobody is there to attach them when it runs.
                let pages = PageAddresses.find(in: prompt).map(PageAddresses.name)
                if !pages.isEmpty {
                    Toggle("Read the web \(pages.count == 1 ? "page" : "pages") it names each time it runs", isOn: $readsPages)
                        .help("Downloads what\u{2019}s at \(pages.formatted(.list(type: .and))) then, and puts its text with the prompt. The model sees only the address otherwise.")
                }

                Picker("Answered by", selection: answerer) {
                    // What the project's own chats get, too.
                    Text(projectAgent.map { "The project\u{2019}s: \($0.name)" } ?? "Default assistant").tag(UUID?.none)
                    ForEach(dataStore.agents) { agent in
                        Text("\(agent.emoji) \(agent.name)").tag(Optional(agent.id))
                    }
                    let pipelines = dataStore.pipelines.filter { !$0.steps.isEmpty }
                    if !pipelines.isEmpty {
                        Section("Pipelines") {
                            ForEach(pipelines) { pipeline in
                                Text("\(pipeline.emoji) \(pipeline.name)").tag(Optional(pipeline.id))
                            }
                        }
                    }
                }

                if !dataStore.projectsForActiveProfile.isEmpty {
                    Picker("Project", selection: $projectID) {
                        Text("None").tag(UUID?.none)
                        ForEach(dataStore.projectsForActiveProfile) { project in
                            Text("\(project.emoji) \(project.name)").tag(Optional(project.id))
                        }
                    }
                    .help("Its answers go in this project, and draw on the project\u{2019}s files and context")
                }

                Picker("Starts", selection: $isForFiles) {
                    Text("At a time").tag(false)
                    Text("When a file arrives").tag(true)
                }
                .pickerStyle(.segmented)

                if isForFiles {
                    filesToTake
                } else {
                    schedule
                }

                Toggle("Save each answer as a file too", isOn: Binding(
                    get: { savesTo != nil },
                    set: { savesTo = $0 ? pickFolder("The folder its answers are saved in", from: nil) : nil }
                ))
                if let place = savesTo {
                    folderRow("Save in", place) { savesTo = pickFolder("The folder its answers are saved in", from: place) ?? place }
                    Picker("As", selection: $savesAs) {
                        Text("Word").tag("docx")
                        Text("Markdown").tag("md")
                    }
                }
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                SaveButton(isDisabled: prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                           || (isForFiles ? folder == nil : needsLaterTime)) { save() }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 480)
    }

    /// An agent or a pipeline, by its id.
    private var answerer: Binding<UUID?> {
        Binding {
            pipelineID ?? agentID
        } set: { id in
            pipelineID = dataStore.pipelines.contains { $0.id == id } ? id : nil
            agentID = pipelineID == nil ? id : nil
        }
    }

    @ViewBuilder
    private var filesToTake: some View {
        folderRow("Folder", folder) { folder = pickFolder("The folder whose new files it runs for", from: folder) ?? folder }
        TextField("Only files named", text: $fileNames, prompt: Text("Any. Or parts of names: invoice, .pdf"))
            .help("One of these has to be in the file\u{2019}s name. Separate several with commas.")
        Text("Each new file is read and sent with the prompt, and gets a chat of its own. Files already there are left alone.")
            .font(AppTheme.Typography.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func folderRow(_ label: String, _ path: String?, choose: @escaping () -> Void) -> some View {
        LabeledContent(label) {
            HStack {
                Text(path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None chosen")
                    .foregroundStyle(path == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path ?? "")
                Button("Choose…", action: choose)
                    .accessibilityLabel("Choose for \(label)")
            }
        }
    }

    /// nil when it's cancelled.
    private func pickFolder(_ message: String, from path: String?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.canCreateDirectories = true
        panel.message = message
        panel.directoryURL = path.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    @ViewBuilder
    private var schedule: some View {
        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)

        Picker("Repeat", selection: $frequency) {
            ForEach(ScheduledRun.Frequency.allCases, id: \.self) { frequency in
                Text(frequency.displayName).tag(frequency)
            }
        }
        .pickerStyle(.segmented)

        if frequency == .once {
            DatePicker("On", selection: $onDate, displayedComponents: .date)
            if hasPassed {
                Text("That time has passed. Pick a later one.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if frequency == .weekly {
            LabeledContent("On") {
                HStack(spacing: 4) {
                    ForEach(Self.weekdayNames(calendar: .current), id: \.number) { day in
                        dayToggle(day.number, name: day.name)
                    }
                }
            }
        }

        if frequency == .monthly {
            Picker("On", selection: $dayOfMonth) {
                ForEach(1...30, id: \.self) { day in
                    Text("Day \(day)").tag(day)
                }
                Text("Last day").tag(31)
            }
            if dayOfMonth == 29 || dayOfMonth == 30 {
                Text("A shorter month runs on its last day.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if frequency != .once {
            Toggle("Archive the last answer, once read, when a new one arrives", isOn: $archivesRead)
                .help("Only if you\u{2019}ve read it, and haven\u{2019}t replied, pinned it or put it in a project")
        }
    }

    /// Sets the fields to what was asked for. Returns what it leaves to do.
    private func fillIn(from wish: AutomationWish) -> String? {
        guard !wish.task.isEmpty else { return "The model couldn’t make an automation of that. Try again, or fill in the fields yourself." }
        prompt = wish.task
        name = wish.name
        readsPages = true
        isForFiles = wish.isForFiles
        if wish.isForFiles {
            folder = wish.folder.flatMap(FolderArrivals.folder)?.path
            fileNames = wish.fileNames
            return folder == nil ? "Choose the folder below." : nil
        }
        if let frequency = wish.frequency { self.frequency = frequency }
        if !wish.weekdays.isEmpty { weekdays = wish.weekdays }
        if let day = wish.dayOfMonth { dayOfMonth = day }
        if let date = wish.date { onDate = date }
        if let hour = wish.hour, let at = Calendar.current.date(bySettingHour: hour, minute: wish.minute, second: 0, of: Date()) {
            time = at
        }
        if wish.frequency == nil { return "It doesn’t say when. Set that below." }
        return wish.hour == nil ? "It doesn’t say what time. Set that below." : nil
    }

    private var hasPassed: Bool {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let slot = Calendar.current.date(bySettingHour: parts.hour ?? 9, minute: parts.minute ?? 0, second: 0, of: onDate)
        return frequency == .once && (slot ?? onDate) <= Date()
    }

    /// One that has run can still have its prompt or name changed.
    private var needsLaterTime: Bool { hasPassed && existing?.isOver != true }

    private var projectAgent: Agent? {
        dataStore.agent(withID: dataStore.project(withID: projectID)?.agentID)
    }

    /// One day of a weekly run. The last one chosen stays on: a run with no
    /// day would never fire.
    private func dayToggle(_ number: Int, name: String) -> some View {
        Toggle(Calendar.current.shortStandaloneWeekdaySymbols[number - 1], isOn: Binding(
            get: { weekdays.contains(number) },
            set: { isOn in
                if isOn {
                    weekdays.insert(number)
                } else if weekdays.count > 1 {
                    weekdays.remove(number)
                }
            }
        ))
        .toggleStyle(.button)
        .controlSize(.small)
        .accessibilityLabel(name)
    }

    private func save() {
        let components = Calendar.current.dateComponents([.hour, .minute], from: time)
        var run = existing ?? ScheduledRun(name: name, prompt: prompt)
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unnamed automation borrows its prompt's first line as a name.
        if trimmedName.isEmpty {
            let firstLine = PageAddresses.shortening(trimmedPrompt.components(separatedBy: .newlines)[0])
            run.name = String(firstLine.prefix(40)) + (firstLine.count > 40 ? "…" : "")
        } else {
            run.name = trimmedName
        }
        run.prompt = trimmedPrompt
        run.agentID = agentID
        run.pipelineID = pipelineID
        run.projectID = projectID
        run.hour = components.hour ?? 9
        run.minute = components.minute ?? 0
        run.frequency = isForFiles ? .daily : frequency
        run.folder = isForFiles ? folder : nil
        let names = fileNames.trimmingCharacters(in: .whitespaces)
        run.fileNames = isForFiles && !names.isEmpty ? names : nil
        run.savesTo = savesTo
        run.savesAs = savesTo == nil ? nil : savesAs
        run.weekday = frequency == .weekly ? weekdays.min() : nil
        run.weekdays = frequency == .weekly && weekdays.count > 1 ? weekdays.sorted() : nil
        run.dayOfMonth = frequency == .monthly ? dayOfMonth : nil
        run.onDate = frequency == .once ? Calendar.current.startOfDay(for: onDate) : nil
        // Given another time, one that's done is on again.
        if existing?.isOver == true, isForFiles || !hasPassed { run.enabled = true }
        // Those are about different files: a new one isn't instead of the last.
        run.archivesRead = isForFiles ? nil : archivesRead
        run.readsPages = PageAddresses.find(in: trimmedPrompt).isEmpty ? nil : readsPages
        onSave(run)
    }
}
