//
//  NotificationPresenter.swift
//  LocalMind
//
//  macOS doesn't show an app's own notifications while it's the frontmost
//  app unless the app says to. With no delegate, "Focus session complete"
//  and the memory warning vanished whenever a LocalMind window had focus.
//

import Foundation
import UserNotifications

nonisolated final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
