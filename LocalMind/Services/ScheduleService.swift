//
//  ScheduleService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import AppKit
import os

/// A prompt that runs on a schedule — "every morning, summarize X" — or for
/// every file that comes into a folder. Results
/// arrive as normal conversations with the sidebar's unread dot.
nonisolated struct ScheduledRun: Identifiable, Codable, Sendable, Hashable {
    enum Frequency: String, Codable, CaseIterable, Sendable {
        case once
        case daily
        case weekdays
        case weekly
        case monthly

        var displayName: String {
            switch self {
            case .once: return "Once"
            case .daily: return "Every day"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            case .monthly: return "Monthly"
            }
        }
    }

    let id: UUID
    var name: String
    var prompt: String
    /// Agent that answers; nil = default assistant.
    var agentID: UUID?
    var hour: Int
    var minute: Int
    var frequency: Frequency
    /// Day a `.weekly` run fires, in `Calendar` numbering (1 = Sunday …
    /// 7 = Saturday). Optional so runs saved before this field existed still
    /// decode; nil falls back to Monday.
    var weekday: Int?
    /// Every day a `.weekly` run fires, when it's more than the one in
    /// `weekday`: Monday, Wednesday and Friday took three automations.
    var weekdays: [Int]?
    /// Day of the month a `.monthly` run fires, 1 to 31. A month without it
    /// fires on its last day, so 31 means the last day of every month.
    var dayOfMonth: Int?
    /// The day a `.once` run fires. After that it's switched off, and stays
    /// in the list until it's deleted or given another day.
    var onDate: Date?
    var enabled: Bool
    var lastRunDate: Date?
    /// When the run was created, switched on or rescheduled. A slot earlier
    /// than this is skipped, so a 9:00 automation made at 15:00 starts
    /// tomorrow instead of firing on the spot. Optional so older runs decode.
    var armedAt: Date?
    /// The profile that made the run: it fires only while that profile is
    /// signed in, into its chats, and only it sees the run in Settings. nil
    /// for runs made before profiles owned them, which every profile shares.
    var profileID: UUID?
    /// The chat with its newest answer.
    var lastChatID: UUID?
    /// Whether that chat goes to the archive once read, when the next
    /// arrives: a daily run left a chat in the sidebar for every day. nil for
    /// runs made before there was a choice, which keep them all.
    var archivesRead: Bool?
    /// The project its chats are made in, with that project's instructions
    /// and files; nil for none.
    var projectID: UUID?
    /// Whether the web pages its prompt names are read each time. nil for
    /// runs made before that, whose model saw only the addresses.
    var readsPages: Bool?
    /// The folder whose new files start it, each with an answer of its own;
    /// nil for one that goes by the clock, whose times are the ones above.
    var folder: String?
    /// Words one of which a file's name has to have, separated by commas.
    var fileNames: String?
    /// The files it was run for that are still in the folder.
    var filesTaken: [String]?
    /// The pipeline that answers instead of an agent.
    var pipelineID: UUID?
    /// The folder each answer is saved in as well, and as what: "docx" or
    /// "md". nil to keep it in its chat alone.
    var savesTo: String?
    var savesAs: String?

    init(
        id: UUID = UUID(),
        name: String,
        prompt: String,
        agentID: UUID? = nil,
        hour: Int = 9,
        minute: Int = 0,
        frequency: Frequency = .daily,
        weekday: Int? = nil,
        weekdays: [Int]? = nil,
        dayOfMonth: Int? = nil,
        onDate: Date? = nil,
        enabled: Bool = true,
        lastRunDate: Date? = nil,
        armedAt: Date? = nil,
        profileID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.agentID = agentID
        self.hour = hour
        self.minute = minute
        self.frequency = frequency
        self.weekday = weekday
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.onDate = onDate
        self.enabled = enabled
        self.lastRunDate = lastRunDate
        self.armedAt = armedAt
        self.profileID = profileID
    }

    /// One that asks what `message` asked in `chat`, as that chat would; nil
    /// when there are no words in it. Files aren't taken along: the prompt is
    /// all an automation has.
    init?(asking message: String, in chat: Conversation) {
        let prompt = ComposerAttachment.split(message).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        self.init(name: "", prompt: prompt, agentID: chat.agentID)
        projectID = chat.projectID
        readsPages = true
        archivesRead = true
    }

    /// Some to begin with, to change before they're saved. They show what an
    /// automation is good for, which "a prompt on a schedule" doesn't.
    static let starters: [ScheduledRun] = {
        var news = ScheduledRun(
            name: "Morning news",
            prompt: "Here is a news feed: https://feeds.bbci.co.uk/news/rss.xml\n\nGive me the five most important stories, a sentence or two each, with a link.",
            hour: 8
        )
        news.readsPages = true
        var starters = [
            news,
            ScheduledRun(
                name: "The day ahead",
                prompt: "What do I have today? Sum it up in a few sentences: what matters most, what clashes, and what I shouldn't forget.",
                hour: 7
            ),
            ScheduledRun(
                name: "Something to learn",
                prompt: "Explain one idea from science, history or art that most people don't know, in about 150 words. Pick it with today's date, {{date}}, so it's a different one each day. End with a question to think about.",
                hour: 9, frequency: .weekdays
            ),
            ScheduledRun(
                name: "Dinners for the week",
                prompt: "Suggest five simple dinners for the week of {{date}}, using what's in season, then one shopping list for all of them, sorted by where things are in the shop.",
                hour: 10, frequency: .weekly, weekday: 7
            )
        ]
        // As a new one made by hand is.
        for index in starters.indices { starters[index].archivesRead = true }
        var invoices = ScheduledRun(
            name: "Invoices in Downloads",
            prompt: "This file just arrived. If it\u{2019}s an invoice or a bill, give me who it\u{2019}s from, the total with its currency, and the day it\u{2019}s due, one per line. If it isn\u{2019}t, say what it is in one sentence."
        )
        invoices.folder = FolderArrivals.folder(called: "Downloads")?.path ?? ""
        invoices.fileNames = "invoice, bill, .pdf"
        return starters + [invoices]
    }()

    /// The pages it reads when it runs.
    var pagesToRead: [URL] { readsPages == true ? PageAddresses.find(in: prompt) : [] }

    /// Whether the signed-in profile `profile` owns or shares this run.
    func belongs(to profile: UUID?) -> Bool {
        profileID == nil || profileID == profile
    }

    /// Whether `other` fires at different times than this run.
    func hasDifferentSchedule(from other: ScheduledRun) -> Bool {
        folder != other.folder || hour != other.hour || minute != other.minute
            || frequency != other.frequency || weeklyDays != other.weeklyDays
            || monthlyDay != other.monthlyDay
            || (frequency == .once && onDate != other.onDate)
    }

    var folderURL: URL? { folder.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    /// When a `.once` run fires; nil for the others.
    func onlySlot(calendar: Calendar) -> Date? {
        guard frequency == .once, let onDate else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: onDate)
    }

    /// Whether it has fired and never will again, so there's nothing to
    /// switch on.
    var isOver: Bool {
        guard folder == nil, frequency == .once, !enabled else { return false }
        return onlySlot(calendar: .current).map { $0 <= Date() } ?? true
    }

    /// The days a `.weekly` run fires on, Monday when none was ever chosen.
    var weeklyDays: Set<Int> {
        let chosen = Set((weekdays ?? []).filter { (1...7).contains($0) })
        return chosen.isEmpty ? [weekday ?? 2] : chosen
    }

    /// The day a `.monthly` run fires on, the first when none was chosen.
    var monthlyDay: Int {
        min(max(dayOfMonth ?? 1, 1), 31)
    }

    /// Row-friendly frequency text — includes the day for weekly runs
    /// ("Weekly (Monday)", "Weekly (Mon, Wed, Fri)") and the date for monthly
    /// ones, so the list shows the full schedule.
    var frequencyDescription: String { frequencyDescription(calendar: .current) }

    func frequencyDescription(calendar: Calendar) -> String {
        switch frequency {
        case .daily, .weekdays:
            return frequency.displayName
        case .once:
            guard let onDate else { return frequency.displayName }
            return "\(frequency.displayName) (\(onDate.formatted(Date.FormatStyle(calendar: calendar).weekday(.abbreviated).day().month(.abbreviated))))"
        case .weekly:
            let days = weeklyDays
            let symbols = days.count == 1 ? calendar.standaloneWeekdaySymbols : calendar.shortStandaloneWeekdaySymbols
            // In the order of this Mac's week, which may start on Monday.
            let names = (0..<symbols.count)
                .map { (calendar.firstWeekday - 1 + $0) % symbols.count }
                .filter { days.contains($0 + 1) }
                .map { symbols[$0] }
            return "\(frequency.displayName) (\(names.joined(separator: ", ")))"
        case .monthly:
            return "\(frequency.displayName) (\(monthlyDay == 31 ? "last day" : "day \(monthlyDay)"))"
        }
    }
}

/// Fires scheduled runs while the app is open (LocalMind lives in the menu
/// bar, so "open" is the common case). A run that was missed earlier in the
/// day catches up on the next tick — launching at 9:47 still runs the 9:00
/// morning briefing — and a weekly or monthly one whose day went by with the
/// Mac off runs the next time LocalMind is open.
@Observable
@MainActor
final class ScheduleService {
    private(set) var runs: [ScheduledRun] = []

    private let dataStore: DataStore
    private let generationService: ChatGenerationService
    private let fileURL: URL
    private var timer: Timer?
    /// The runs whose pages are being read, before their chat is made.
    private var readingPages: Set<UUID> = []
    /// The runs whose folder is being looked in.
    private var looking: Set<UUID> = []
    /// Why nothing comes of a run's folder, for its row in Settings.
    private(set) var folderProblems: [UUID: String] = [:]
    /// Reads one page; tests have their own.
    var readPage: @MainActor (URL) async throws -> ComposerAttachment = ScheduleService.pageOnline
    private let ticksEnabled: Bool

    init(dataStore: DataStore, generationService: ChatGenerationService, fileURLOverride: URL? = nil, startTicking: Bool = true) {
        self.dataStore = dataStore
        self.generationService = generationService
        self.ticksEnabled = startTicking
        if let fileURLOverride {
            fileURL = fileURLOverride
        } else {
            let dir = AppFolder.support
                .appendingPathComponent("LocalMind", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("scheduled_runs.json")
        }
        load()
        updateTimerState()
        // The service lives as long as the app; the weak capture keeps a
        // test's discarded instance from acting on later notifications.
        NotificationCenter.default.addObserver(forName: .profileDeleted, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.deleteRuns(ownedBy: id) }
        }
    }

    /// The signed-in profile's automations, for Settings.
    var visibleRuns: [ScheduledRun] {
        let profile = activeProfileID
        return runs.filter { $0.belongs(to: profile) }
    }

    /// Read through the data store's defaults: the store owns that key, and
    /// in tests it points at an isolated suite.
    private var activeProfileID: UUID? {
        dataStore.defaults.string(forKey: "activeProfileID").flatMap(UUID.init(uuidString:))
    }

    // MARK: - CRUD

    func save(_ run: ScheduledRun, now: Date = Date()) {
        var run = run
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            let stored = runs[index]
            // An editor opened before the run last fired carries the older
            // date; keeping it would make the run fire a second time today.
            if let fired = stored.lastRunDate, run.lastRunDate.map({ $0 < fired }) ?? true {
                run.lastRunDate = fired
            }
            if run.enabled, !stored.enabled || run.hasDifferentSchedule(from: stored) {
                run.armedAt = now
            }
            // Fired while its editor was open: that would switch it on again,
            // though it has no run left to make.
            if run.frequency == .once, stored.isOver, run.enabled,
               Self.nextRun(run, after: now, calendar: .current) == nil {
                run.enabled = false
            }
            run.lastChatID = stored.lastChatID
            run.filesTaken = stored.filesTaken
            if run.folder != stored.folder || run.fileNames != stored.fileNames { folderProblems[run.id] = nil }
            runs[index] = run
        } else {
            if run.enabled, run.armedAt == nil { run.armedAt = now }
            if run.profileID == nil { run.profileID = activeProfileID }
            runs.append(run)
        }
        persist()
        updateTimerState()
    }

    func delete(_ run: ScheduledRun) {
        runs.removeAll { $0.id == run.id }
        persist()
        updateTimerState()
    }

    /// Removes a deleted profile's automations. Shared runs stay.
    func deleteRuns(ownedBy profile: UUID) {
        let before = runs.count
        runs.removeAll { $0.profileID == profile }
        guard runs.count != before else { return }
        persist()
        updateTimerState()
    }

    // MARK: - Scheduling

    /// Pure due-check so the logic is unit-testable: due when a slot has
    /// passed that the run hasn't fired for.
    nonisolated static func isDue(_ run: ScheduledRun, now: Date, calendar: Calendar) -> Bool {
        owedSlot(run, now: now, calendar: calendar) != nil
    }

    /// The slot that has passed without the run firing, if there is one.
    /// Today's on a day the run fires. On another day, the last one of a
    /// weekly or monthly run, or the only one there was: with the Mac closed that Monday, the week's
    /// review was skipped altogether. Yesterday's daily run isn't made up
    /// for, as the next is hours away.
    nonisolated private static func owedSlot(_ run: ScheduledRun, now: Date, calendar: Calendar) -> Date? {
        guard run.enabled, run.folder == nil else { return nil }
        func owed(on day: Date) -> Date? {
            guard let slot = calendar.date(bySettingHour: run.hour, minute: run.minute, second: 0, of: day),
                  slot <= now else { return nil }
            if let armed = run.armedAt, slot < armed { return nil }
            return hasRun(run, forSlot: slot, calendar: calendar) ? nil : slot
        }
        if fires(run, on: now, calendar: calendar) { return owed(on: now) }
        // Without a date it was set up or last ran, there's no telling
        // whether an earlier day's slot was ever its to fill.
        guard [.once, .weekly, .monthly].contains(run.frequency),
              run.armedAt != nil || run.lastRunDate != nil else { return nil }
        let today = calendar.startOfDay(for: now)
        for offset in 1...31 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today),
                  fires(run, on: day, calendar: calendar) else { continue }
            return owed(on: day)
        }
        return nil
    }

    /// Whether the run already fired for `slot`: once a day, unless it was
    /// rescheduled since. Moving a 9:00 run that had fired to 15:00 used to
    /// skip 15:00 that day, though the editor's new time was still ahead.
    nonisolated private static func hasRun(_ run: ScheduledRun, forSlot slot: Date, calendar: Calendar) -> Bool {
        guard let last = run.lastRunDate else { return false }
        // A slot made up for on a later day.
        if last >= slot { return true }
        guard calendar.isDate(last, inSameDayAs: slot) else { return false }
        let rescheduledSince = run.armedAt.map { $0 > last } ?? false
        return !rescheduledSince
    }

    /// Whether the run's frequency includes the day `date` falls on.
    nonisolated static func fires(_ run: ScheduledRun, on date: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        switch run.frequency {
        case .once: return run.onDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        case .daily: return true
        case .weekdays: return weekday != 1 && weekday != 7 // not Sunday / Saturday
        case .weekly: return run.weeklyDays.contains(weekday)
        case .monthly:
            let lastDay = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
            return calendar.component(.day, from: date) == min(run.monthlyDay, lastDay)
        }
    }

    /// When the run fires next, by the same rules as `isDue`: a slot that has
    /// passed without running is still owed and comes back as is.
    /// nil when the run is switched off.
    nonisolated static func nextRun(_ run: ScheduledRun, after now: Date, calendar: Calendar) -> Date? {
        guard run.enabled, run.folder == nil else { return nil }
        if let owed = owedSlot(run, now: now, calendar: calendar) { return owed }
        // Which may be further off than the others are looked for.
        if run.frequency == .once { return run.onlySlot(calendar: calendar).flatMap { $0 > now ? $0 : nil } }
        let today = calendar.startOfDay(for: now)
        for offset in 0...62 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  fires(run, on: day, calendar: calendar),
                  let slot = calendar.date(bySettingHour: run.hour, minute: run.minute, second: 0, of: day)
            else { continue }
            if let armed = run.armedAt, slot < armed { continue }
            if hasRun(run, forSlot: slot, calendar: calendar) { continue }
            return slot
        }
        return nil
    }

    /// The 30-second timer only exists while there's an enabled run to fire —
    /// no point waking the app forever when the automations list is empty.
    private func updateTimerState() {
        guard ticksEnabled else { return }
        let hasWork = runs.contains(where: \.enabled)
        if hasWork, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.tick()
                }
            }
            // Catch up anything already due right after launch.
            Task { @MainActor [weak self] in
                self?.tick()
            }
        } else if !hasWork {
            timer?.invalidate()
            timer = nil
        }
    }

    func tick(now: Date = Date()) {
        // Hold off until a run can actually succeed and be delivered: right
        // after launch backend detection is still in flight, and before
        // sign-in the result conversation would be orphaned (profile-less).
        // lastRunDate isn't stamped until fire(), so the 30-second timer
        // retries and the catch-up behaviour is preserved.
        // Reads the profile through the data store's defaults rather than
        // `.standard` — the store owns that key, and in tests it points at an
        // isolated suite so a parallel test process can't flip this check.
        guard generationService.hasAvailableBackend, let profile = activeProfileID else { return }
        let calendar = Calendar.current
        // Another profile's runs wait for it to sign in; a slot missed
        // meanwhile still catches up that day, as at launch.
        for run in runs where run.belongs(to: profile) && Self.isDue(run, now: now, calendar: calendar) {
            fire(run, at: now)
        }
        for run in runs where run.enabled && run.folder != nil && run.belongs(to: profile) {
            Task { await lookInFolder(of: run, at: now) }
        }
    }

    /// Runs it for the next file in its folder. One at a time, the next once
    /// the last has its answer: twenty invoices dropped in together would
    /// all be asked about at once.
    func lookInFolder(of run: ScheduledRun, at now: Date = Date()) async {
        guard let folder = run.folderURL, !isAnswering(run), looking.insert(run.id).inserted else { return }
        defer { looking.remove(run.id) }
        let restored = dataStore.defaults.object(forKey: Backup.restoredAtKey) as? Date ?? .distantPast
        let start = max(run.armedAt ?? now, restored), taken = Set(run.filesTaken ?? []), names = run.fileNames
        let found = await Task.detached(priority: .utility) {
            FolderArrivals.since(start, in: folder, taken: taken, named: names)
        }.value
        guard let found else { return folderProblems[run.id] = Self.noFolder }
        folderProblems[run.id] = nil
        guard let file = found.files.first, await FolderArrivals.isWhole(file) else { return }
        // Changed, switched off or deleted meanwhile.
        guard let index = runs.firstIndex(where: { $0.id == run.id }), runs[index].enabled,
              runs[index].folder == run.folder, runs[index].belongs(to: activeProfileID),
              // An answer of its own, saved there while it looked.
              !(runs[index].filesTaken ?? []).contains(file.lastPathComponent) else { return }
        // One deleted since and saved again is new.
        runs[index].filesTaken = (runs[index].filesTaken ?? [])
            .filter { found.names.contains($0) || !taken.contains($0) } + [file.lastPathComponent]
        runs[index].lastRunDate = now
        persist()
        await deliver(runs[index], for: file, at: now)
    }

    private static let noFolder = "Its folder can\u{2019}t be opened. It may have been moved, or macOS keeps LocalMind out of it."

    /// The prompt with a file, which is read as one attached to a chat is.
    private func deliver(_ run: ScheduledRun, for file: URL, at date: Date) async {
        guard readingPages.insert(run.id).inserted else { return }
        let name = file.lastPathComponent
        let text = await DocumentImporter.extractTextInBackground(from: file, priority: .utility, keepingPages: true)
            .map { DocumentPages.labelled($0, name: name) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        readingPages.remove(run.id)
        guard runs.contains(where: { $0.id == run.id }), run.belongs(to: activeProfileID) else { return }
        var question = PromptSnippet.expandVariables(in: run.prompt, date: date, clipboard: nil)
        if text.isEmpty { question += "\n\n(\(name) couldn\u{2019}t be read: LocalMind found no text in it.)" }
        ask(
            ComposerAttachment.message(text: question, attachments: text.isEmpty ? [] : [ComposerAttachment(name: name, fullText: text, source: file)]),
            for: run, title: "\(name) \u{2014} \(run.name)", emoji: "📥"
        )
    }

    /// Whether "Run now" can deliver a result right now.
    var canRunNow: Bool {
        generationService.hasAvailableBackend && dataStore.defaults.string(forKey: "activeProfileID") != nil
    }

    /// Runs an automation immediately, to try it out. Its schedule is left
    /// alone: running the 9:00 briefing at 8:00 doesn't skip the 9:00 run.
    func runNow(_ run: ScheduledRun, now: Date = Date()) {
        guard canRunNow, run.belongs(to: activeProfileID) else { return }
        guard let folder = run.folderURL else { return deliver(run, at: now) }
        // With the file that came last, whenever that was.
        let names = run.fileNames
        Task {
            let found = await Task.detached { FolderArrivals.since(.distantPast, in: folder, named: names) }.value
            folderProblems[run.id] = found == nil ? Self.noFolder
                : found?.files.isEmpty == true ? "There\u{2019}s no file in its folder yet that it would run for." : nil
            if let file = found?.files.last { await deliver(run, for: file, at: now) }
        }
    }

    private func fire(_ run: ScheduledRun, at date: Date) {
        var updated = run
        updated.lastRunDate = date
        if run.frequency == .once { updated.enabled = false }
        save(updated, now: date)
        deliver(run, at: date)
    }

    private func deliver(_ run: ScheduledRun, at date: Date) {
        // The result is a plain conversation — the unread dot delivers it.
        // {{date}} and {{time}} fill in as they do in snippets; the clipboard
        // isn't read for an unattended run.
        let stamp = date.formatted(date: .abbreviated, time: .omitted)
        let prompt = PromptSnippet.expandVariables(in: run.prompt, date: date, clipboard: nil)
        let pages = run.pagesToRead
        let title = "\(run.name) — \(stamp)"
        guard !pages.isEmpty else { return ask(prompt, for: run, title: title) }
        guard readingPages.insert(run.id).inserted else { return }
        Task {
            var read: [ComposerAttachment] = []
            var question = prompt
            for page in pages {
                do {
                    read.append(try await readPage(page))
                } catch {
                    // Said in the chat, to the model too: it would answer as
                    // if there were nothing new there.
                    question += "\n\n(\(PageAddresses.name(of: page)) couldn\u{2019}t be read: \(error.localizedDescription))"
                }
            }
            readingPages.remove(run.id)
            // Deleted meanwhile, or somebody else signed in.
            guard runs.contains(where: { $0.id == run.id }), run.belongs(to: activeProfileID) else { return }
            ask(ComposerAttachment.message(text: question, attachments: read), for: run, title: title)
        }
    }

    /// A page as it is now. A Mac just woken for the morning's run has no
    /// network for the first seconds, so that's waited for.
    static func pageOnline(_ url: URL) async throws -> ComposerAttachment {
        var attempts = 0
        while true {
            do {
                let page = try await WebPageImporter.fetch(url)
                return ComposerAttachment(name: page.name, fullText: page.labelledText, source: url)
            } catch let error as URLError where attempts < 3 && [
                .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed
            ].contains(error.code) {
                attempts += 1
                try await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func ask(_ prompt: String, for run: ScheduledRun, title: String, emoji: String = "⏰") {
        let conversation = Conversation(
            title: title,
            messages: [ChatMessage(role: .user, content: prompt)],
            toolType: .chat,
            emoji: emoji,
            agentID: run.agentID,
            // One since deleted leaves its chats among the others.
            projectID: dataStore.project(withID: run.projectID)?.id
        )
        dataStore.saveConversation(conversation)
        // One since deleted leaves the agent, or the default assistant.
        let pipeline = dataStore.pipelines.first { $0.id == run.pipelineID && !$0.steps.isEmpty }
        generationService.start(conversationID: conversation.id, pipeline: pipeline)
        if run.savesTo != nil { Task { await saveAnswer(in: conversation.id, of: run, steps: pipeline?.steps.count ?? 1) } }
        guard let index = runs.firstIndex(where: { $0.id == run.id }) else { return }
        let previous = lastChat(of: runs[index])
        runs[index].lastChatID = conversation.id
        persist()
        if runs[index].archivesRead == true, let previous, isDoneWith(previous, madeIn: run.projectID) {
            dataStore.setArchived(true, for: [previous])
        }
    }

    /// Puts the answer in the folder chosen for it, once it's written.
    private func saveAnswer(in chat: UUID, of run: ScheduledRun, steps: Int) async {
        await generationService.waitUntilFinished(chat)
        guard let folder = run.savesTo, let conversation = dataStore.conversations.first(where: { $0.id == chat }),
              let answer = conversation.messages.last, answer.role == .assistant,
              // A pipeline stopped between two steps ends with a draft.
              !answer.isFailureNotice, !answer.wasStopped, conversation.messages.count > steps else { return }
        let ext = run.savesAs == "md" ? "md" : "docx"
        let file = Self.freeName(for: conversation.title, ext: ext, in: URL(fileURLWithPath: folder, isDirectory: true))
        // Saved in the folder it takes files from, it isn't one of them: it
        // would be answered, and that answer too, without end.
        if let index = runs.firstIndex(where: { $0.id == run.id }), runs[index].folder != nil {
            runs[index].filesTaken = (runs[index].filesTaken ?? []) + [file.lastPathComponent]
            persist()
        }
        do {
            if ext == "md" {
                try Data(ConversationExport.visibleText(of: answer).utf8).write(to: file, options: .withoutOverwriting)
            } else {
                let drawn = await DiagramRenderer.shared.withPictures([answer]).first ?? answer
                try WordDocument.answer(drawn, paper: NSPrintInfo.shared.paperSize).write(to: file, options: .withoutOverwriting)
            }
            folderProblems[run.id] = nil
        } catch {
            folderProblems[run.id] = "Its answer couldn\u{2019}t be saved in \(URL(fileURLWithPath: folder).lastPathComponent): \(error.localizedDescription) It\u{2019}s in its chat."
        }
    }

    /// "Briefing.docx", or "Briefing 2.docx" where there's one already.
    nonisolated static func freeName(for title: String, ext: String, in folder: URL) -> URL {
        let name = ConversationExport.fileName(for: title).replacingOccurrences(of: "_", with: " ")
        var file = folder.appendingPathComponent("\(name).\(ext)"), number = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(name) \(number).\(ext)")
            number += 1
        }
        return file
    }

    /// The chat with the run's newest answer, if it's still there.
    func lastChat(of run: ScheduledRun) -> Conversation? {
        guard let id = run.lastChatID, dataStore.belongsToActiveProfile(id) else { return nil }
        return dataStore.conversations.first { $0.id == id }
    }

    /// Whether that answer is being written, or waits for its turn.
    func isAnswering(_ run: ScheduledRun) -> Bool {
        readingPages.contains(run.id)
            || (runs.first { $0.id == run.id } ?? run).lastChatID.map(generationService.isStreaming) ?? false
    }

    /// Read, and nothing done with it: not one gone on with, pinned, put in
    /// another project, or with a message begun in it.
    private func isDoneWith(_ chat: Conversation, madeIn projectID: UUID?) -> Bool {
        chat.messages.count(where: { $0.role == .user }) == 1
            && chat.messages.last?.role == .assistant
            && !generationService.isStreaming(chat.id) && !generationService.hasUnseenReply(chat.id)
            && !chat.isPinned && (chat.projectID == nil || chat.projectID == projectID) && !dataStore.hasDraft(chat.id)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            runs = try JSONDecoder().decode([ScheduledRun].self, from: data)
        } catch {
            // The file is kept aside, and what can be read of it carries on:
            // one damaged automation used to stop all the others.
            UnreadableFile.setAside(fileURL, error: error)
            runs = ExportedList<ScheduledRun>(data)?.items ?? []
            if !runs.isEmpty { persist() }
        }
    }

    private func persist() {
        do {
            try JSONEncoder().encode(runs).write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error("Automations not saved: \(error.localizedDescription, privacy: .public)")
            SaveFailureReporter.report(error)
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "Automations")
}
