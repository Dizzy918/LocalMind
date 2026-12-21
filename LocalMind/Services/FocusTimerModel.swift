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
        guard let endDate else { return 0 }
        return max(0, Int(endDate.timeIntervalSince(now).rounded(.up)))
    }

    /// Share of the session already done, 0…1.
    var progress: Double {
        guard let session, session.durationSeconds > 0 else { return 0 }
        return 1 - Double(remainingSeconds) / Double(session.durationSeconds)
    }

    func start(minutes: Int, goal: String, dataStore: DataStore, at date: Date = Date()) {
        stopTicker()
        if let replaced = session { alerts.cancel(replaced) }
        let session = FocusSession(
            durationMinutes: max(1, minutes), aiGeneratedGoal: goal, startedAt: date,
            profileID: dataStore.activeProfileIDForNewItems
        )
        let endDate = date.addingTimeInterval(TimeInterval(session.durationSeconds))
        self.session = session
        self.dataStore = dataStore
        self.endDate = endDate
        now = date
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
        dataStore?.saveFocusSession(finished)
        session = nil
        endDate = nil
        now = date
        if !completed { alerts.cancel(finished) }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private static func notificationID(for session: FocusSession) -> String {
        "focus-session-\(session.id.uuidString)"
    }

    private static func scheduleNotification(for session: FocusSession, at endDate: Date) {
        NotificationPermission.ask()
        let content = UNMutableNotificationContent()
        content.title = "Focus session complete 🎉"
        content.body = session.aiGeneratedGoal.isEmpty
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
