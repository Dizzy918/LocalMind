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

import Accessibility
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
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard !NSApplication.shared.isActive else {
            Self.announce(answer, in: conversation.title)
            return
        }
        // An answer that finished after its profile signed out isn't shown
        // to whoever is signed in now: the notification would give away the
        // chat's title and the answer's first line.
        if let owner = conversation.profileID,
           owner.uuidString != UserDefaults.standard.string(forKey: "activeProfileID") { return }
        // On screen in the floating bubble, which shows over other apps:
        // it's being read already.
        guard !BubbleWindowController.shared.isShowing(conversation.id) else { return }
        finishedWhileAway.insert(conversation.id)
        updateBadge()

        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body) = Self.words(for: conversation, answer: answer)
        content.userInfo = [Self.conversationKey: conversation.id.uuidString]
        let request = UNNotificationRequest(
            identifier: "answer-\(conversation.id.uuidString)", content: content, trigger: nil
        )
        // Permission was asked for when the answer started (ChatGenerationService.start).
        UNUserNotificationCenter.current().add(request)
    }

    /// Tells VoiceOver that an answer is there, and how it starts. Sending a
    /// message was followed by silence, however long the answer took. Not
    /// when answers are read aloud anyway.
    static func announce(_ answer: String, in title: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, !UserDefaults.standard.bool(forKey: "autoReadResponses") else { return }
        AccessibilityNotification.Announcement(announcement(of: answer, in: title)).post()
    }

    nonisolated static func announcement(of answer: String, in title: String) -> String {
        "\(title) answered: \(preview(of: answer, limit: 300))"
    }

    /// Takes a chat's notice out of Notification Center once the chat has
    /// been read or deleted, so it doesn't point at an answer already seen
    /// or a chat that's gone.
    func withdraw(conversationID: UUID) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        // Read from the bubble, or deleted: the Dock icon kept counting it.
        if finishedWhileAway.remove(conversationID) != nil { updateBadge() }
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: ["answer-\(conversationID.uuidString)"])
    }

    private func appBecameActive() {
        finishedWhileAway.removeAll()
        updateBadge()
    }

    private func updateBadge() {
        NSApplication.shared.dockTile.badgeLabel = finishedWhileAway.isEmpty ? nil : String(finishedWhileAway.count)
    }

    /// macOS keeps notifications and shows them on the lock screen. For a
    /// temporary chat it says only that the answer is there.
    nonisolated static func words(for conversation: Conversation, answer: String) -> (title: String, body: String) {
        conversation.isTemporary
            ? ("Temporary Chat", "Your answer is ready.")
            : (conversation.title, preview(of: answer))
    }

    /// The start of an answer on one line, without its thinking or Markdown.
    nonisolated static func preview(of answer: String, limit: Int = 160) -> String {
        MarkdownPlainText.oneLine(answer.strippingThinkBlocks, limit: limit)
    }
}
