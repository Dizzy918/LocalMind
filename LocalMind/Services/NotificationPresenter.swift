//
//  NotificationPresenter.swift
//  LocalMind
//
//  macOS doesn't show an app's own notifications while it's the frontmost
//  app unless the app says to. With no delegate, "Focus session complete"
//  and the memory warning vanished whenever a LocalMind window had focus.
//

import AppKit
import Foundation
import UserNotifications

nonisolated final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// A click on "answer ready" opens its chat.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        guard let raw = response.notification.request.content.userInfo[AnswerNotifier.conversationKey] as? String,
              let id = UUID(uuidString: raw) else { return }
        await MainActor.run {
            NSApplication.shared.activate(ignoringOtherApps: true)
            FrontWindow.show(id)
        }
    }
}

/// Asks for permission to notify when something is about to want it: an
/// answer on its way, a focus session started, an automation saved. It used
/// to be asked at launch, which put the system prompt on top of the
/// first-run wizard before anything had happened to notify about. macOS only
/// ever shows the prompt once; after that, asking returns at once.
///
/// Badges are asked for too: macOS keeps the count of new answers off the
/// Dock icon of an app that notifies without having asked for them.
enum NotificationPermission {
    static func ask() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}
