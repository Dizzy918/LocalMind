//
//  AnswerNotifier.swift
//  LocalMind
//
//  A local model can take minutes over a long answer, and people switch to
//  another app meanwhile. Nothing said when it was done: now the Dock icon
//  counts the answers that came in while LocalMind was in the background,
//  and a notification (which can be turned off in Settings → General) names
//  the chat and opens it when clicked.
//

import AppKit
import Foundation
import UserNotifications

final class AnswerNotifier {
    static let shared = AnswerNotifier()

    /// Settings → General → Notifications; on unless turned off.
    nonisolated static let enabledKey = "notifyWhenAnswerReady"
    /// Where a notification's chat is kept in its user info.
    nonisolated static let conversationKey = "conversationID"

    /// Chats whose answer came in while the app was in the background.
    private var finishedWhileAway: Set<UUID> = []
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in AnswerNotifier.shared.appBecameActive() }
        }
    }

    func answerFinished(in conversation: Conversation, answer: String) {
        // Under test the runner is never the active app.
        guard !NSApplication.shared.isActive, NSClassFromString("XCTestCase") == nil else { return }
        // An answer that finished after its profile signed out isn't shown
        // to whoever is signed in now: the notification would give away the
        // chat's title and the answer's first line.
        if let owner = conversation.profileID,
           owner.uuidString != UserDefaults.standard.string(forKey: "activeProfileID") { return }
        finishedWhileAway.insert(conversation.id)
        NSApplication.shared.dockTile.badgeLabel = String(finishedWhileAway.count)

        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = conversation.title
        content.body = Self.preview(of: answer)
        content.userInfo = [Self.conversationKey: conversation.id.uuidString]
        let request = UNNotificationRequest(
            identifier: "answer-\(conversation.id.uuidString)", content: content, trigger: nil
        )
        // Asked for at launch too; asking again changes nothing once answered.
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        center.add(request)
    }

    /// Takes a chat's notice out of Notification Center once the chat has
    /// been read or deleted, so it doesn't point at an answer already seen
    /// or a chat that's gone.
    func withdraw(conversationID: UUID) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: ["answer-\(conversationID.uuidString)"])
    }

    private func appBecameActive() {
        finishedWhileAway.removeAll()
        NSApplication.shared.dockTile.badgeLabel = nil
    }

    /// The start of an answer on one line, without its thinking or Markdown.
    nonisolated static func preview(of answer: String, limit: Int = 160) -> String {
        MarkdownPlainText.oneLine(answer.strippingThinkBlocks, limit: limit)
    }
}
