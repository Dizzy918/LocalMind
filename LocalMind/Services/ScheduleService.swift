//
//  ScheduleService.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import Foundation
import os

/// A prompt that runs on a schedule — "every morning, summarize X". Results
/// arrive as normal conversations with the sidebar's unread dot.
nonisolated struct ScheduledRun: Identifiable, Codable, Sendable, Hashable {
    enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily
        case weekdays
        case weekly

        var displayName: String {
            switch self {
            case .daily: return "Every day"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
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

    init(
        id: UUID = UUID(),
        name: String,
        prompt: String,
        agentID: UUID? = nil,
        hour: Int = 9,
        minute: Int = 0,
        frequency: Frequency = .daily,
        weekday: Int? = nil,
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
        self.enabled = enabled
        self.lastRunDate = lastRunDate
        self.armedAt = armedAt
        self.profileID = profileID
    }

    /// Whether the signed-in profile `profile` owns or shares this run.
    func belongs(to profile: UUID?) -> Bool {
        profileID == nil || profileID == profile
    }

    /// Whether `other` fires at different times than this run.
    func hasDifferentSchedule(from other: ScheduledRun) -> Bool {
        hour != other.hour || minute != other.minute
            || frequency != other.frequency || weekday != other.weekday
    }

    /// Row-friendly frequency text — includes the day for weekly runs
    /// ("Weekly (Monday)") so the list shows the full schedule.
    var frequencyDescription: String {
        guard frequency == .weekly else { return frequency.displayName }
        let symbols = Calendar.current.standaloneWeekdaySymbols
        let index = max(0, min(symbols.count - 1, (weekday ?? 2) - 1))
        return "\(frequency.displayName) (\(symbols[index]))"
    }
}

/// Fires scheduled runs while the app is open (LocalMind lives in the menu
/// bar, so "open" is the common case). A run that was missed earlier in the
/// day catches up on the next tick — launching at 9:47 still runs the 9:00
/// morning briefing.
@Observable
@MainActor
final class ScheduleService {
    private(set) var runs: [ScheduledRun] = []

    private let dataStore: DataStore
    private let generationService: ChatGenerationService
    private let fileURL: URL
    private var timer: Timer?
    private let ticksEnabled: Bool

    init(dataStore: DataStore, generationService: ChatGenerationService, fileURLOverride: URL? = nil, startTicking: Bool = true) {
        self.dataStore = dataStore
        self.generationService = generationService
        self.ticksEnabled = startTicking
        if let fileURLOverride {
            fileURL = fileURLOverride
        } else {
            let dir = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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

    /// Pure due-check so the logic is unit-testable: due when the scheduled
    /// time has passed today, it hasn't already run today, and the frequency
    /// allows today.
    nonisolated static func isDue(_ run: ScheduledRun, now: Date, calendar: Calendar) -> Bool {
        guard run.enabled, fires(run, on: now, calendar: calendar) else { return false }
        guard let scheduledToday = calendar.date(bySettingHour: run.hour, minute: run.minute, second: 0, of: now),
              now >= scheduledToday else { return false }
        if let armed = run.armedAt, scheduledToday < armed { return false }
        return !hasRun(run, forSlot: scheduledToday, calendar: calendar)
    }

    /// Whether the run already fired for `slot`: once a day, unless it was
    /// rescheduled since. Moving a 9:00 run that had fired to 15:00 used to
    /// skip 15:00 that day, though the editor's new time was still ahead.
    nonisolated private static func hasRun(_ run: ScheduledRun, forSlot slot: Date, calendar: Calendar) -> Bool {
        guard let last = run.lastRunDate, calendar.isDate(last, inSameDayAs: slot) else { return false }
        let rescheduledSince = run.armedAt.map { $0 > last } ?? false
        return !(rescheduledSince && slot > last)
    }

    /// Whether the run's frequency includes the day `date` falls on.
    nonisolated static func fires(_ run: ScheduledRun, on date: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        switch run.frequency {
        case .daily: return true
        case .weekdays: return weekday != 1 && weekday != 7 // not Sunday / Saturday
        case .weekly: return weekday == (run.weekday ?? 2)
        }
    }

    /// When the run fires next, by the same rules as `isDue`: a slot that has
    /// passed today without running is still owed and comes back as is.
    /// nil when the run is switched off.
    nonisolated static func nextRun(_ run: ScheduledRun, after now: Date, calendar: Calendar) -> Date? {
        guard run.enabled else { return nil }
        let today = calendar.startOfDay(for: now)
        for offset in 0...8 {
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
    }

    /// Whether "Run now" can deliver a result right now.
    var canRunNow: Bool {
        generationService.hasAvailableBackend && dataStore.defaults.string(forKey: "activeProfileID") != nil
    }

    /// Runs an automation immediately, to try it out. Its schedule is left
    /// alone: running the 9:00 briefing at 8:00 doesn't skip the 9:00 run.
    func runNow(_ run: ScheduledRun, now: Date = Date()) {
        guard canRunNow, run.belongs(to: activeProfileID) else { return }
        deliver(run, at: now)
    }

    private func fire(_ run: ScheduledRun, at date: Date) {
        var updated = run
        updated.lastRunDate = date
        save(updated, now: date)
        deliver(run, at: date)
    }

    private func deliver(_ run: ScheduledRun, at date: Date) {
        // The result is a plain conversation — the unread dot delivers it.
        // {{date}} and {{time}} fill in as they do in snippets; the clipboard
        // isn't read for an unattended run.
        let stamp = date.formatted(date: .abbreviated, time: .omitted)
        let prompt = PromptSnippet.expandVariables(in: run.prompt, date: date, clipboard: nil)
        let conversation = Conversation(
            title: "⏰ \(run.name) — \(stamp)",
            messages: [ChatMessage(role: .user, content: prompt)],
            toolType: .chat,
            emoji: "⏰",
            agentID: run.agentID
        )
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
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
