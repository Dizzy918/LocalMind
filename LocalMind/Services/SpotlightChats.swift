//
//  SpotlightChats.swift
//  LocalMind
//
//  Chats among Spotlight's results (Settings → General), for whoever turns
//  that on. Spotlight's index is this Mac's own; still, a chat then shows
//  outside LocalMind, so it's off until asked for, and holds only the
//  signed-in profile's chats, never temporary ones.
//

import AppKit
import CoreSpotlight
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
final class SpotlightChats {
    static let shared = SpotlightChats()
    nonisolated static let enabledKey = "chatsInSpotlight"

    private let index = CSSearchableIndex(name: "chats")
    /// What Spotlight has: each chat with a mark that changes when it does.
    private var known: [UUID: String]
    private let knownURL: URL
    private var chats: () -> [Conversation] = { [] }
    private var waiting: Task<Void, Never>?
    private var isStale = false

    /// In Caches, so a backup doesn't tell another Mac it's already done.
    private init() {
        knownURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalMind", isDirectory: true)
            .appendingPathComponent("spotlight.json")
        known = (try? JSONDecoder().decode([UUID: String].self, from: Data(contentsOf: knownURL))) ?? [:]
    }

    /// Keeps Spotlight in step from now on.
    func follow(_ dataStore: DataStore, _ profileStore: ProfileStore) {
        chats = {
            guard UserDefaults.standard.bool(forKey: Self.enabledKey), profileStore.isSignedIn else { return [] }
            return dataStore.conversationsForActiveProfile(includeArchived: true).filter { !$0.isTemporary }
        }
        watch(dataStore, profileStore)
        updateSoon()
    }

    private func watch(_ dataStore: DataStore, _ profileStore: ProfileStore) {
        withObservationTracking {
            _ = dataStore.conversations
            _ = profileStore.currentProfileID
        } onChange: {
            // `shared`, the only one there is, and there for good.
            Task { @MainActor in
                Self.shared.watch(dataStore, profileStore)
                Self.shared.updateSoon()
            }
        }
    }

    /// In a moment, not at once: a chat changes many times while it's
    /// answered.
    func updateSoon() {
        guard waiting == nil else {
            isStale = true
            return
        }
        waiting = Task {
            try? await Task.sleep(for: .seconds(3))
            isStale = false
            await update()
            waiting = nil
            // Something changed while that was going on.
            if isStale { updateSoon() }
        }
    }

    private func update() async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let current = chats()
        let marks = Dictionary(current.map { ($0.id, Self.mark(of: $0)) }, uniquingKeysWith: { $1 })
        let (changed, gone) = Self.changes(from: known, to: marks)
        guard !changed.isEmpty || !gone.isEmpty else { return }
        do {
            if marks.isEmpty {
                // Also what an earlier copy of the app may have left.
                try await index.deleteAllSearchableItems()
            } else if !gone.isEmpty {
                try await index.deleteSearchableItems(withIdentifiers: gone.map(\.uuidString))
            }
            for id in gone { known[id] = nil }
            // A few at a time: a long history is a lot of text at once.
            let wanted = current.filter { changed.contains($0.id) }
            for start in stride(from: 0, to: wanted.count, by: 50) {
                let some = Array(wanted[start..<min(start + 50, wanted.count)])
                let items = await Task.detached(priority: .utility) { some.map(Self.item) }.value
                try await index.indexSearchableItems(items)
                for chat in some { known[chat.id] = marks[chat.id] }
            }
        } catch {
            // Tried again with the next change, or at the next launch.
        }
        try? FileManager.default.createDirectory(at: knownURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(known).write(to: knownURL, options: .atomic)
    }

    /// Changes when a chat's words, title or tags do.
    nonisolated static func mark(of chat: Conversation) -> String {
        let words = ([chat.title] + chat.tags).joined(separator: "\n")
        // Not `hashValue`, which is another one at every launch.
        let sum = words.utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) }
        return "\(chat.updatedAt.timeIntervalSince1970) \(chat.messages.count) \(sum)"
    }

    nonisolated static func changes(from known: [UUID: String], to current: [UUID: String]) -> (changed: Set<UUID>, gone: Set<UUID>) {
        (Set(current.filter { known[$0.key] != $0.value }.keys), Set(known.keys).subtracting(current.keys))
    }

    nonisolated static func item(for chat: Conversation) -> CSSearchableItem {
        let about = CSSearchableItemAttributeSet(contentType: .plainText)
        about.title = chat.title
        about.displayName = chat.title
        if let answer = chat.messages.last(where: { $0.role == .assistant })?.content {
            about.contentDescription = AnswerNotifier.preview(of: answer, limit: 300)
        }
        about.textContent = String(chat.messages
            .map { MarkdownPlainText.oneLine($0.content.strippingThinkBlocks, limit: .max) }
            .joined(separator: "\n")
            .prefix(200_000))
        about.keywords = chat.tags
        about.contentCreationDate = chat.createdAt
        about.contentModificationDate = chat.updatedAt
        let item = CSSearchableItem(uniqueIdentifier: chat.id.uuidString, domainIdentifier: "chats", attributeSet: about)
        // Left to itself, Spotlight forgets an item after a month.
        item.expirationDate = .distantFuture
        return item
    }

    /// The chat of a result that was clicked in Spotlight.
    nonisolated static func chat(in activity: NSUserActivity) -> UUID? {
        guard activity.activityType == CSSearchableItemActionType,
              let raw = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return UUID(uuidString: raw)
    }
}

/// Opens the chat of a result clicked in Spotlight. A window's
/// `onContinueUserActivity` was never called for one.
final class SpotlightResultOpener: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard let id = SpotlightChats.chat(in: userActivity) else { return false }
        FrontWindow.show(id)
        return true
    }
}
