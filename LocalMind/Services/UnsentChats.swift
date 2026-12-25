//
//  UnsentChats.swift
//  LocalMind
//
//  New chats with something typed in them and never sent. They aren't in the
//  sidebar, and their text was kept under an id nothing led to: opening
//  another chat, closing the tab or quitting lost it. The welcome screen
//  offers the latest.
//

import Foundation

extension DataStore {
    nonisolated static let unsentChatsKey = "unsentChats"
    /// The oldest are let go past this many.
    nonisolated static let unsentChatsLimit = 10

    /// Those of the profile in use, the latest first. Not one that's open: a
    /// message being typed in one window was offered in the next, and opened
    /// there too, each window saved its own version of it.
    var unsentChatsToOffer: [Conversation] {
        let profile = defaults.string(forKey: "activeProfileID").flatMap(UUID.init(uuidString:))
        return unsentChats.reversed().filter { chat in
            chat.profileID == profile && !openChatIDs.values.contains { $0.contains(chat.id) }
        }
    }

    /// Called whenever a chat's draft is saved: a new chat is remembered
    /// while it has one. A temporary chat never is.
    func noteUnsent(_ chat: Conversation) {
        // Deleted while it was open: its view saves what was typed once more
        // as it goes, and the new chat after it offered that as unsent.
        guard !deletedChatIDs.contains(chat.id) else { return discardUnsent(chat.id) }
        guard !chat.isTemporary, chat.messages.isEmpty, hasDraft(chat.id),
              !conversations.contains(where: { $0.id == chat.id }) else {
            forgetUnsent([chat.id])
            return
        }
        var chat = inAListThatExists(chat)
        if chat.profileID == nil {
            chat.profileID = defaults.string(forKey: "activeProfileID").flatMap(UUID.init(uuidString:))
        }
        var kept = unsentChats.filter { $0.id != chat.id }
        kept.append(chat)
        for old in kept.dropLast(Self.unsentChatsLimit) { removeDraft(of: old.id) }
        setUnsentChats(Array(kept.suffix(Self.unsentChatsLimit)))
    }

    /// A new chat with files in its message box, waiting for a question.
    func unsentChat(with files: [ComposerAttachment]) -> Conversation {
        let chat = Conversation(title: "New Conversation")
        if let data = try? JSONEncoder().encode(files) {
            defaults.set(data, forKey: Self.draftAttachmentsKey(for: chat.id))
        }
        noteUnsent(chat)
        return unsentChats.first { $0.id == chat.id } ?? chat
    }

    /// They were sent, or their tab or profile is gone for good.
    func forgetUnsent(_ ids: Set<UUID>) {
        guard unsentChats.contains(where: { ids.contains($0.id) }) else { return }
        setUnsentChats(unsentChats.filter { !ids.contains($0.id) })
    }

    /// Throws one away with what was typed.
    func discardUnsent(_ id: UUID) {
        forgetUnsent([id])
        removeDraft(of: id)
    }

    /// The start of what was typed, or what waits to go with it.
    func unsentPreview(of id: UUID) -> String {
        let text = (defaults.string(forKey: Self.draftKey(for: id)) ?? "")
            .split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ")
        if !text.isEmpty { return text.count > 60 ? String(text.prefix(60)) + "…" : text }
        if let data = defaults.data(forKey: Self.draftAttachmentsKey(for: id)),
           let files = try? JSONDecoder().decode([ComposerAttachment].self, from: data), let first = files.first {
            return first.name
        }
        return "Picture"
    }

    func savedUnsentChats() -> [Conversation] {
        defaults.data(forKey: Self.unsentChatsKey).flatMap { try? JSONDecoder().decode([Conversation].self, from: $0) } ?? []
    }
}
