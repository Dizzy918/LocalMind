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

    /// Called when a session runs to the end. Tests swap it out.
    var onComplete: (FocusSession) -> Void = FocusTimerModel.postCompletionNotification

    private var ticker: Timer?
    private weak var dataStore: DataStore?

    var isActive: Bool { session != nil }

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
        let session = FocusSession(durationMinutes: max(1, minutes), aiGeneratedGoal: goal, startedAt: date)
        self.session = session
        self.dataStore = dataStore
        now = date
        endDate = date.addingTimeInterval(TimeInterval(session.durationSeconds))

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
        finished.completedAt = date
        finished.wasCompleted = completed
        finished.userNotes = finished.aiGeneratedGoal
        dataStore?.saveFocusSession(finished)
        session = nil
        endDate = nil
        now = date
        if completed { onComplete(finished) }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    static func postCompletionNotification(_ session: FocusSession) {
        let content = UNMutableNotificationContent()
        content.title = "Focus session complete 🎉"
        content.body = session.aiGeneratedGoal.isEmpty
            ? "You stayed focused for \(session.durationMinutes) minutes."
            : "\(session.durationMinutes) minutes on: \(session.aiGeneratedGoal)"
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
