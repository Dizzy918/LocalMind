//
//  FocusTimerModel.swift
//  LocalMind
//
//  The running focus session, kept outside the Focus Timer window so closing
//  the window doesn't stop the clock. The view used to own the timer: it was
//  invalidated when the view went away and the session was never finished or
//  saved. The countdown is worked out from the end time rather than by
//  counting ticks, so it stays right across sleep and while menus are open.
//

import Foundation
import UserNotifications

@Observable
@MainActor
final class FocusTimerModel {
    static let shared = FocusTimerModel()

    private(set) var session: FocusSession?
    private(set) var endDate: Date?
    /// Moved on by the ticker so views showing the countdown redraw.
    private(set) var now = Date()
    /// What was left when it was paused; nil while the clock runs.
    private(set) var pausedWith: TimeInterval?
    /// The clock runs for a break, which isn't kept as a session.
    private(set) var isBreak = false
    /// When the last session ran to its end, and how long it was.
    private(set) var lastCompleted: (at: Date, minutes: Int)?
    /// What's left, in minutes begun, for the menu bar. Kept apart from the
    /// countdown so the menu bar redraws once a minute, not twice a second.
    private(set) var minutesLeft: Int?

    /// Books the "session complete" alert for when a session ends and takes
    /// it back if the session is stopped early. Tests swap it out.
    var alerts = Alerts.system

    struct Alerts {
        var schedule: (FocusSession, Date) -> Void
        var cancel: (FocusSession) -> Void

        /// The system delivers the alert at the end time itself. Posting it
        /// when the countdown noticed the end made it late whenever App Nap
        /// had slowed the timer — which it does to a background app, and
        /// during a focus session LocalMind is in the background.
        static let system = Alerts(schedule: FocusTimerModel.scheduleNotification,
                                   cancel: FocusTimerModel.cancelNotification)
    }

    private var ticker: Timer?
    private weak var dataStore: DataStore?

    var isActive: Bool { session != nil }
    var isPaused: Bool { pausedWith != nil }

    init() {
        // A session keeps to its profile: signing out stops it, saved as
        // stopped early, rather than leave its goal on screen for whoever
        // signs in next.
        NotificationCenter.default.addObserver(forName: .profileSignedOut, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated {
                guard let self, let owner = self.session?.profileID, owner == id else { return }
                self.finish(completed: false)
            }
        }
    }

    var remainingSeconds: Int {
        guard let left = pausedWith ?? endDate?.timeIntervalSince(now) else { return 0 }
        return max(0, Int(left.rounded(.up)))
    }

    /// "24:59".
    var countdown: String { Self.clock(remainingSeconds) }

    static func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// Share of the session already done, 0…1.
    var progress: Double {
        guard let session, session.durationSeconds > 0 else { return 0 }
        return 1 - Double(remainingSeconds) / Double(session.durationSeconds)
    }

    /// How long a break to offer: a session has just run to its end. Not
    /// long afterwards, when there has been one of its own.
    func breakOffered(at date: Date = Date()) -> Int? {
        guard !isActive, let lastCompleted, date.timeIntervalSince(lastCompleted.at) < 15 * 60 else { return nil }
        return lastCompleted.minutes < 45 ? 5 : 10
    }

    func startBreak(minutes: Int, dataStore: DataStore, at date: Date = Date()) {
        start(minutes: minutes, goal: "", dataStore: dataStore, isBreak: true, at: date)
    }

    /// Stops the clock until `resume`. A phone call used to cost the session:
    /// the clock ran on, or it was stopped and started over.
    func pause(at date: Date = Date()) {
        tick(at: date)
        guard let session, let endDate, !isPaused else { return }
        pausedWith = endDate.timeIntervalSince(date)
        self.endDate = nil
        stopTicker()
        alerts.cancel(session)
    }

    func resume(at date: Date = Date()) {
        guard var session, let left = pausedWith else { return }
        // Its alert gets a new name: macOS takes the old one back in its own
        // time, and could take the new one with it.
        session.alertID = UUID()
        self.session = session
        pausedWith = nil
        run(session, until: date.addingTimeInterval(left), from: date)
    }

    func start(minutes: Int, goal: String, dataStore: DataStore, isBreak: Bool = false, at date: Date = Date()) {
        if let replaced = session { alerts.cancel(replaced) }
        let session = FocusSession(
            durationMinutes: max(1, minutes), aiGeneratedGoal: goal, startedAt: date,
            profileID: dataStore.activeProfileIDForNewItems
        )
        self.session = session
        self.dataStore = dataStore
        self.isBreak = isBreak
        pausedWith = nil
        lastCompleted = nil
        run(session, until: date.addingTimeInterval(TimeInterval(session.durationSeconds)), from: date)
    }

    private func run(_ session: FocusSession, until endDate: Date, from date: Date) {
        stopTicker()
        self.endDate = endDate
        now = date
        updateMinutesLeft()
        alerts.schedule(session, endDate)

        // .common, so the countdown keeps moving while a menu is open or a
        // list is being scrolled.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func tick(at date: Date = Date()) {
        now = date
        if session != nil, remainingSeconds == 0 {
            finish(completed: true, at: date)
        }
        updateMinutesLeft()
    }

    private func updateMinutesLeft() {
        let minutes = isActive ? (remainingSeconds + 59) / 60 : nil
        if minutes != minutesLeft { minutesLeft = minutes }
    }

    /// Ends the session, saving it as completed or stopped early.
    func finish(completed: Bool, at date: Date = Date()) {
        stopTicker()
        guard var finished = session else { return }
        // A session that ran out while the Mac slept is noticed on waking,
        // hours later; it was completed when its time was up.
        finished.completedAt = completed ? min(date, endDate ?? date) : date
        finished.wasCompleted = completed
        finished.userNotes = finished.aiGeneratedGoal
        if !isBreak { dataStore?.saveFocusSession(finished) }
        lastCompleted = completed && !isBreak ? (at: finished.completedAt ?? date, minutes: finished.durationMinutes) : nil
        session = nil
        endDate = nil
        pausedWith = nil
        isBreak = false
        updateMinutesLeft()
        now = date
        if !completed { alerts.cancel(finished) }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private static func notificationID(for session: FocusSession) -> String {
        "focus-session-\((session.alertID ?? session.id).uuidString)"
    }

    private static func scheduleNotification(for session: FocusSession, at endDate: Date) {
        NotificationPermission.ask()
        let content = UNMutableNotificationContent()
        let isBreak = shared.isBreak
        content.title = isBreak ? "Your break is over" : "Focus session complete 🎉"
        content.body = isBreak ? "Ready for another session?" : session.aiGeneratedGoal.isEmpty
            ? "You stayed focused for \(session.durationMinutes) minutes."
            : "\(session.durationMinutes) minutes on: \(session.aiGeneratedGoal)"
        content.sound = .default
        // A date rather than an interval: it's the clock time that counts,
        // however long the Mac sleeps in between.
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: endDate)
        let request = UNNotificationRequest(identifier: notificationID(for: session),
                                            content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    private static func cancelNotification(for session: FocusSession) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [notificationID(for: session)])
    }
}
