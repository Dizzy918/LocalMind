//
//  ChatMemoryStore.swift
//  LocalMind
//
//  On-device memory across conversations. Past exchanges are kept and
//  recalled by the words they share with a new message, so the assistant can
//  say "we discussed this last week".
//  Opt-in ("rememberPastChats"), stored locally in chat_memory.json.
//

import Foundation
import NaturalLanguage
import os

nonisolated struct ChatMemoryEntry: Codable, Sendable, Identifiable {
    let id: UUID
    let conversationID: UUID
    var title: String
    let text: String
    let updatedAt: Date
}

nonisolated struct ChatMemoryHit: Sendable {
    let title: String
    let text: String
    let date: Date
}

private nonisolated struct ChatMemoryArchive: Codable, Sendable {
    var entries: [ChatMemoryEntry]
    var indexedExchangeCounts: [UUID: Int]
    /// Signature of the already-indexed exchange prefix per conversation, so an
    /// edit to an earlier turn (which changes the text but not the count) is
    /// detected and read again. Optional so archives written before this
    /// field decode cleanly.
    var contentSignatures: [UUID: Int]?
    /// Optional for the same reason.
    var forgottenUntil: [UUID: Date]?
}

@Observable
@MainActor
final class ChatMemoryStore {
    static let shared = ChatMemoryStore()

    private(set) var entries: [ChatMemoryEntry] = [] {
        didSet {
            wordIndex = nil
            entriesVersion &+= 1
        }
    }
    /// The words of `entries`, made for the first question after a change.
    @ObservationIgnored private var wordIndex: LexicalIndex?
    /// Tells an index made in the background from `entries` as they were
    /// from one of them as they are.
    @ObservationIgnored private var entriesVersion = 0
    /// How many exchanges of each conversation are already indexed, so
    /// re-indexing after a new turn only adds the new ones.
    private var indexedExchangeCounts: [UUID: Int] = [:]
    /// Signature of the indexed exchange prefix per conversation — lets us tell
    /// an *edit* to an old turn apart from an *append* of a new one.
    private var contentSignatures: [UUID: Int] = [:]
    /// When each chat was last forgotten with "Forget everything". What was
    /// said before then stays out for good: the next launch found those chats
    /// missing from the index and quietly remembered all of them again.
    private var forgottenUntil: [UUID: Date] = [:]
    private let fileURL: URL
    /// Counts forgets and requests to index, and notes when each chat last
    /// had one, so that a backfill leaves out the chats deleted, or indexed
    /// afresh, since it began.
    private var moment = 0
    private var forgottenAt: [UUID: Int] = [:]
    private var indexedAt: [UUID: Int] = [:]
    private var allForgottenAt = 0

    private func wasForgotten(_ id: UUID, since start: Int) -> Bool {
        allForgottenAt > start || forgottenAt[id, default: 0] > start
    }

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "rememberPastChats")
    }

    init(fileURLOverride: URL? = nil) {
        if let fileURLOverride {
            fileURL = fileURLOverride
        } else {
            let dir = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("LocalMind", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("chat_memory.json")
        }
        load()
    }

    var entryCount: Int { entries.count }

    /// How many exchanges are remembered from these conversations — one
    /// profile's, say, since the index is shared by every profile.
    func entryCount(within conversations: Set<UUID>) -> Int {
        entries.filter { conversations.contains($0.conversationID) }.count
    }

    // MARK: - Indexing

    /// Indexes any exchanges of this conversation that aren't in it yet.
    /// Cheap when nothing changed; call after every completed generation.
    func indexConversation(_ conversation: Conversation) async {
        guard Self.isEnabled, !conversation.isTemporary else { return }
        moment += 1
        indexedAt[conversation.id] = moment
        index(conversation)
    }

    private func index(_ conversation: Conversation) {
        let messages: [ChatMessage]
        if let until = forgottenUntil[conversation.id] {
            messages = conversation.messages.filter { $0.timestamp > until }
        } else {
            messages = conversation.messages
        }
        let exchanges = Self.exchanges(from: messages)
        var alreadyIndexed = indexedExchangeCounts[conversation.id] ?? 0

        // If the already-indexed portion changed (an edited/re-rolled earlier
        // turn), what's kept of it is stale — drop it and start over. A pure append leaves the prefix signature untouched.
        let priorPrefixSignature = Self.signature(of: exchanges.prefix(alreadyIndexed))
        if alreadyIndexed > 0, let stored = contentSignatures[conversation.id], stored != priorPrefixSignature {
            entries.removeAll { $0.conversationID == conversation.id }
            alreadyIndexed = 0
        }

        guard exchanges.count > alreadyIndexed else {
            // Nothing new to add. Still refresh the title — it's AI-generated
            // shortly after the first exchange, and recalled snippets should
            // show the real one — and persist if anything actually changed.
            let titleChanged = refreshTitle(conversation)
            let newSignature = Self.signature(of: exchanges[...])
            let signatureChanged = contentSignatures[conversation.id] != newSignature
            contentSignatures[conversation.id] = newSignature
            indexedExchangeCounts[conversation.id] = exchanges.count
            if titleChanged || signatureChanged { save() }
            return
        }
        let new = exchanges[alreadyIndexed...].map {
            ChatMemoryEntry(id: UUID(), conversationID: conversation.id, title: conversation.title,
                            text: $0, updatedAt: conversation.updatedAt)
        }
        // The words known so far still hold; only the new ones are added.
        // Taken out first, so they're added in place rather than to a copy.
        var known = wordIndex
        wordIndex = nil
        known?.add(new.map(Self.searchable))
        entries += new
        wordIndex = known
        indexedExchangeCounts[conversation.id] = exchanges.count
        contentSignatures[conversation.id] = Self.signature(of: exchanges[...])
        refreshTitle(conversation)
        save()
    }

    /// Order-sensitive, launch-stable signature of a run of exchanges (FNV-1a).
    /// Swift's `hashValue` is per-process randomized, so it can't be persisted
    /// and compared across launches — this can.
    private static func signature<S: Sequence>(of exchanges: S) -> Int where S.Element == String {
        var hash: UInt64 = 1469598103934665603
        for exchange in exchanges {
            for byte in exchange.utf8 {
                hash = (hash ^ UInt64(byte)) &* 1099511628211
            }
            hash = (hash ^ 0x1F) &* 1099511628211 // record separator
        }
        return Int(bitPattern: UInt(truncatingIfNeeded: hash))
    }

    /// Backfills the index for conversations updated since they were last
    /// indexed — run once on launch when the feature is on.
    func syncAll(_ conversations: [Conversation]) async {
        guard Self.isEnabled else { return }
        let start = moment
        for conversation in conversations where !conversation.messages.isEmpty {
            // These are copies from when this began, and a long history takes
            // a while. A chat deleted meanwhile used to be remembered anyway,
            // for good, and one answered meanwhile lost its newest exchange.
            guard !wasForgotten(conversation.id, since: start),
                  indexedAt[conversation.id, default: 0] <= start else { continue }
            await indexConversation(conversation)
            await Task.yield()
        }
    }

    /// Drops everything remembered from one conversation (called on delete).
    func forget(conversationID: UUID) {
        forget(conversationIDs: [conversationID])
    }

    /// The same for several, writing the index once.
    func forget(conversationIDs ids: Set<UUID>) {
        moment += 1
        let before = entries.count
        entries.removeAll { ids.contains($0.conversationID) }
        for id in ids {
            forgottenAt[id] = moment
            indexedExchangeCounts[id] = nil
            contentSignatures[id] = nil
            forgottenUntil[id] = nil
        }
        if entries.count != before { save() }
    }

    /// Drops everything remembered from these conversations, for good,
    /// leaving other profiles' memory alone.
    func forget(conversations ids: Set<UUID>, now: Date = Date()) {
        moment += 1
        for id in ids { forgottenAt[id] = moment }
        entries.removeAll { ids.contains($0.conversationID) }
        for id in ids {
            indexedExchangeCounts[id] = nil
            contentSignatures[id] = nil
            forgottenUntil[id] = now
        }
        if !ids.isEmpty { save() }
    }

    /// Lets what was forgotten in these conversations be remembered again:
    /// switching the feature on asks for the past chats there are.
    func allowRemembering(conversations ids: Set<UUID>) {
        for id in ids where forgottenUntil.removeValue(forKey: id) != nil {
            // Only the exchanges since then are indexed; start over.
            entries.removeAll { $0.conversationID == id }
            indexedExchangeCounts[id] = nil
            contentSignatures[id] = nil
        }
    }

    /// Wipes the whole memory index.
    func forgetEverything() {
        moment += 1
        allForgottenAt = moment
        entries.removeAll()
        indexedExchangeCounts.removeAll()
        contentSignatures.removeAll()
        forgottenUntil.removeAll()
        save()
    }

    // MARK: - Recall

    /// The past exchanges from *other* conversations that are about what
    /// `query` is, best first.
    ///
    /// They're found by the words they share. English ones were compared by
    /// Apple's on-device vectors, and for most questions those brought up
    /// chats that had nothing to do with them, ahead of one that did.
    ///
    /// - Parameter allowed: when given, only these conversations may be
    ///   recalled. The index is shared by every profile on the Mac, so
    ///   without this one profile's chats were recalled into another's.
    func recall(
        _ query: String,
        excluding conversationID: UUID,
        within allowed: Set<UUID>? = nil,
        topK: Int = 3
    ) async -> [ChatMemoryHit] {
        guard Self.isEnabled, !entries.isEmpty else { return [] }
        let candidates = entries
        let known = wordIndex, version = entriesVersion
        // Off the main actor: years of chats are a lot of words.
        let (index, hits) = await Task.detached(priority: .userInitiated) { () -> (LexicalIndex, [ChatMemoryHit]) in
            let index = known ?? LexicalIndex(documents: candidates.map(Self.searchable))
            let matches = index.closeMatches(for: query)
            var found: [(entry: ChatMemoryEntry, score: Double)] = []
            for entry in candidates where entry.conversationID != conversationID {
                guard let score = matches[entry.id], allowed?.contains(entry.conversationID) ?? true else { continue }
                found.append((entry, score))
            }
            // Equally good matches: the newer one first.
            found.sort { $0.score == $1.score ? $0.entry.updatedAt > $1.entry.updatedAt : $0.score > $1.score }
            let hits = found.prefix(topK).map {
                ChatMemoryHit(title: $0.entry.title, text: $0.entry.text, date: $0.entry.updatedAt)
            }
            return (index, hits)
        }.value
        if version == entriesVersion { wordIndex = index }
        return hits
    }

    /// An entry as the word index has it.
    nonisolated private static func searchable(_ entry: ChatMemoryEntry) -> (id: UUID, text: String) {
        (entry.id, "\(entry.title)\n\(entry.text)")
    }

    /// Whether `text` is clearly not English. A short question can be taken
    /// for another language, so it has to be fairly certain.
    nonisolated static func isInAnotherLanguage(_ text: String) -> Bool {
        // Cyrillic, Greek, Arabic and the like can't be English, however
        // unsure a short question leaves it which language it is: a few words
        // of Bulgarian could as well be Russian or Macedonian.
        let letters = text.prefix(1000).unicodeScalars.filter(\.properties.isAlphabetic)
        if letters.count > 2, letters.count(where: { $0.value > 0x24F }) * 2 > letters.count { return true }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1000)))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first else { return false }
        return language != .english && confidence > 0.8
    }

    // MARK: - Chunking

    /// One memory unit per user↔assistant exchange, truncated so a recall
    /// snippet stays compact in the prompt. Answers normally keep their
    /// thinking apart already; any still inline is left out so the snippet
    /// is the answer.
    nonisolated static func exchanges(from messages: [ChatMessage]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < messages.count {
            if messages[index].role == .user {
                // The question before any attached file: the file comes first
                // in the message, and filled the 300 characters on its own.
                var text = "User: \(ChatGenerationService.retrievalQuery(from: messages[index].content, limit: 300))"
                if index + 1 < messages.count, messages[index + 1].role == .assistant {
                    // An error isn't something the assistant said: "can't
                    // reach the model" used to be recalled into other chats.
                    let reply = messages[index + 1]
                    if !reply.isFailureNotice {
                        let answer = reply.forModel.content.strippingThinkBlocks
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        text += "\nAssistant: \(answer.prefix(400))"
                    }
                    index += 1
                }
                result.append(text)
            }
            index += 1
        }
        return result
    }

    /// Updates cached titles for a conversation's entries. Returns whether any
    /// entry actually changed, so callers can decide whether to persist.
    @discardableResult
    private func refreshTitle(_ conversation: Conversation) -> Bool {
        var changed = false
        for i in entries.indices where entries[i].conversationID == conversation.id && entries[i].title != conversation.title {
            entries[i].title = conversation.title
            changed = true
        }
        return changed
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let archive: ChatMemoryArchive
        do {
            archive = try JSONDecoder().decode(ChatMemoryArchive.self, from: data)
        } catch {
            UnreadableFile.setAside(fileURL, error: error)
            return
        }
        entries = archive.entries
        indexedExchangeCounts = archive.indexedExchangeCounts
        contentSignatures = archive.contentSignatures ?? [:]
        forgottenUntil = archive.forgottenUntil ?? [:]
        // Exchanges that couldn't be embedded used to be left out. Chats
        // missing some are read again, from the start.
        let kept = Dictionary(grouping: entries, by: \.conversationID).mapValues(\.count)
        let incomplete = Set(indexedExchangeCounts.filter { kept[$0.key, default: 0] < $0.value }.keys)
        guard !incomplete.isEmpty else { return }
        entries.removeAll { incomplete.contains($0.conversationID) }
        for id in incomplete {
            indexedExchangeCounts[id] = nil
            contentSignatures[id] = nil
        }
    }

    /// Saves after every answer, so the encoding and writing happen off the
    /// main thread, in order. `waitForPendingSaves` lets them finish at quit.
    private func save() {
        let archive = ChatMemoryArchive(
            entries: entries,
            indexedExchangeCounts: indexedExchangeCounts,
            contentSignatures: contentSignatures,
            forgottenUntil: forgottenUntil.isEmpty ? nil : forgottenUntil
        )
        let url = fileURL
        let tickets = saveTickets, ticket = tickets.issue()
        Self.saveQueue.async {
            // Indexing a long history saves after each chat; a save with a
            // newer one queued behind it has nothing left to write.
            guard tickets.isLatest(ticket) else { return }
            do {
                try JSONEncoder().encode(archive).write(to: url, options: .atomic)
            } catch {
                Self.logger.error("Chat memory not saved: \(error.localizedDescription, privacy: .public)")
                SaveFailureReporter.report(error)
            }
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "ChatMemory")

    private nonisolated static let saveQueue = DispatchQueue(label: "com.localmind.chat-memory-save", qos: .utility)
    /// One per store: each writes its own file.
    private let saveTickets = LatestTicket()

    /// Blocks until every save asked for so far is on disk.
    nonisolated static func waitForPendingSaves() {
        saveQueue.sync {}
    }
}
