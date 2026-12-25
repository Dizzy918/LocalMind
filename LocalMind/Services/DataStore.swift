//
//  DataStore.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation
import Compression
import os

/// Simple JSON file-based persistence for conversations and focus sessions.
///
/// Data is stored under `~/Library/Application Support/LocalMind/` with
/// one JSON file per entity (gzip-compressed when >50KB), organised into subdirectories:
///   - `conversations/`
///   - `focus_sessions/`
///   - `custom_tools/`
///
/// Supports:
///   - **Gzip compression** for large conversations (>50KB)
///   - **Lazy pagination** — only metadata loaded initially, full messages on demand
///   - **Incremental saves** — appends new messages instead of full re-encode
///   - **Full-text search** — case-insensitive substring search over the loaded conversations
@Observable
final class DataStore {
    private(set) var conversations: [Conversation] = [] {
        didSet {
            lastSearch = nil
            placesAreCurrent = false
            knownTags = nil
        }
    }
    /// What `allTags` last found; every row's menu asks.
    @ObservationIgnored private var knownTags: (profile: UUID?, tags: [String])?
    /// Where each chat is in `conversations`. See `place(of:)`.
    @ObservationIgnored private var places: [UUID: Int] = [:]
    @ObservationIgnored private var placesAreCurrent = false
    /// The last search and what it found, until a chat changes. The sidebar
    /// asks again whenever it's drawn, for a hover or an unread dot too, and
    /// each time read the whole history through.
    @ObservationIgnored private var lastSearch: (terms: [String], profile: UUID?, found: [Conversation])?
    private(set) var focusSessions: [FocusSession] = []
    private(set) var customTools: [CustomTool] = []
    /// Tools' new names by their old ones since launch. A chat being
    /// answered, or not sent yet, is saved with a copy that has the old one.
    @ObservationIgnored private var renamedTools: [String: String] = [:]
    /// Tools and projects deleted since launch, which such a copy, or a chat
    /// deleted before them, still names.
    @ObservationIgnored private var deletedTools: Set<String> = []
    @ObservationIgnored private var deletedProjects: Set<UUID> = []
    private(set) var agents: [Agent] = []
    private(set) var promptSnippets: [PromptSnippet] = []
    private(set) var projects: [Project] = []
    private(set) var pipelines: [AgentPipeline] = []
    private(set) var studyDecks: [StudyDeck] = []
    private(set) var presentations: [Presentation] = []
    private(set) var podcasts: [Podcast] = []
    private(set) var mindMaps: [MindMap] = []
    private(set) var plans: [Plan] = []
    private(set) var miniApps: [MiniApp] = []
    private(set) var readingBooks: [ReadingBook] = []
    private(set) var notes: [Note] = []
    /// New chats typed in and never sent, the latest last; see `noteUnsent`.
    private(set) var unsentChats: [Conversation] = []
    /// Chats deleted since launch, and not brought back; see `noteUnsent`.
    @ObservationIgnored private(set) var deletedChatIDs: Set<UUID> = []
    /// The chats each window has open: on screen, or in a tab.
    var openChatIDs: [UUID: Set<UUID>] = [:]
    /// The chat last deleted from the sidebar, kept so Undo can bring it back.
    private(set) var recentlyDeleted: DeletedConversation?

    /// A deleted chat with the unsent draft it had.
    nonisolated struct DeletedConversation: Identifiable {
        let conversation: Conversation
        let draft: Any?
        let draftAttachments: Any?
        let draftImage: Any?
        var deletedAt = Date()
        /// Chats deleted along with it, when several were chosen.
        var others: [DeletedConversation] = []
        var id: UUID { conversation.id }

        /// The title in quotes, or "5 chats".
        var name: String {
            others.isEmpty ? "\"\(conversation.title)\"" : "\(others.count + 1) chats"
        }
    }

    /// How long the sidebar offers to undo a delete, in seconds.
    nonisolated static let undoOfferPeriod: TimeInterval = 10

    /// The chat just deleted, for the sidebar's "Deleted … Undo". Only for a
    /// moment, and only to the profile whose chat it was: each window opened
    /// later offered it again, and so did the next profile to sign in, which
    /// showed them the chat's title.
    var recentlyDeletedToOffer: DeletedConversation? {
        recentlyDeletedToOffer(at: Date())
    }

    func recentlyDeletedToOffer(at now: Date) -> DeletedConversation? {
        guard let deleted = recentlyDeleted, deleted.conversation.profileID == activeProfileID(),
              now.timeIntervalSince(deleted.deletedAt) < Self.undoOfferPeriod else { return nil }
        return deleted
    }

    private let fileManager = FileManager.default
    let baseDirectory: URL

    /// Told which conversations were just deleted, so work still running for
    /// them (an answer being written) can be dropped rather than saved back.
    @ObservationIgnored var onConversationsDeleted: (([UUID]) -> Void)?

    /// Where profile scoping reads `activeProfileID`. Production uses
    /// `.standard`; tests inject an isolated suite so the profile filter can't
    /// be polluted by another parallel test process sharing `.standard`.
    let defaults: UserDefaults

    /// Persistence failures used to vanish into `try?` — a failed save meant
    /// silent data loss. They're at least visible in Console now.
    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "DataStore")

    nonisolated private static let compressionThreshold = 50_000 // 50KB

    /// Conversation files are encoded, compressed and written here, off the
    /// main thread: a long chat with pictures is megabytes, and each answer
    /// saved it on the main thread. Deletions go through the same queue, so
    /// a delete can't be overtaken by a save of the chat still on its way.
    nonisolated private static let conversationWrites = DispatchQueue(label: "com.localmind.conversation-writes", qos: .utility)

    /// Blocks until every queued conversation write and delete has reached
    /// the disk: at quit, and before conversations are read back.
    nonisolated static func waitForPendingSaves() {
        conversationWrites.sync {}
    }
    private let pageSize = 20

    // MARK: - Initialization

    init() {
        defaults = .standard
        let appSupport = AppFolder.support
        let oldBaseDirectory = appSupport.appendingPathComponent("LocalAIHelper", isDirectory: true)
        baseDirectory = appSupport.appendingPathComponent("LocalMind", isDirectory: true)

        if fileManager.fileExists(atPath: oldBaseDirectory.path) && !fileManager.fileExists(atPath: baseDirectory.path) {
            do {
                try fileManager.moveItem(at: oldBaseDirectory, to: baseDirectory)
                Self.logger.info("Migrated data directory from LocalAIHelper to LocalMind")
            } catch {
                Self.logger.error("Failed to migrate data directory: \(error.localizedDescription, privacy: .public)")
            }
        }

        ensureDirectories()
        loadAll()
        adoptOrphansForExistingProfile()
        seedDefaultAgentsIfNeeded()
        seedDefaultPipelinesIfNeeded()
        observeProfileDeletion()
    }

    /// Test-only initializer that lets the suite point at an isolated
    /// temp directory instead of the user's real Application Support
    /// folder. Production code MUST use `init()`; this overload exists
    /// only so XCTest can run without polluting the user's chat history.
    init(baseDirectoryOverride: URL, defaults: UserDefaults? = nil) {
        // Default each test store to its own throwaway suite so profile-scoping
        // reads are deterministic regardless of what another parallel test
        // process writes to `.standard`.
        self.defaults = defaults ?? UserDefaults(suiteName: "LocalMindTests-\(UUID().uuidString)") ?? .standard
        baseDirectory = baseDirectoryOverride
        ensureDirectories()
        loadAll()
        observeProfileDeletion()
    }

    /// A deleted profile's focus sessions and projects go with it. Its chats are deleted
    /// by whoever deletes the profile, before it goes.
    private func observeProfileDeletion() {
        NotificationCenter.default.addObserver(forName: .profileDeleted, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated {
                self?.deleteFocusSessions(ownedBy: id)
                self?.deleteProjects(ownedBy: id)
                self?.deleteDecks(ownedBy: id)
                self?.deletePresentations(ownedBy: id)
                self?.deletePodcasts(ownedBy: id)
                self?.deleteMindMaps(ownedBy: id)
                self?.deletePlans(ownedBy: id)
                self?.deleteMiniApps(ownedBy: id)
                self?.deleteReadingBooks(ownedBy: id)
                self?.deleteNotes(ownedBy: id)
                self?.deleteUnsentChats(ownedBy: id)
            }
        }
    }

    /// Upgrade path: if profiles already exist (user signed in on a prior
    /// build) but conversations are still orphans (created before the
    /// profile feature shipped), claim them for the currently-active
    /// profile. Without this, those conversations would silently
    /// disappear from the sidebar after the upgrade.
    private func adoptOrphansForExistingProfile() {
        guard let raw = defaults.string(forKey: "activeProfileID"),
              let uuid = UUID(uuidString: raw) else { return }
        let hasOrphans = conversations.contains { $0.profileID == nil }
        guard hasOrphans else { return }
        claimOrphanConversations(forProfile: uuid)
    }

    // MARK: - Directory Management

    private func ensureDirectories() {
        let dirs = ["conversations", "focus_sessions", "custom_tools", "agents", "prompt_snippets", "projects", "pipelines", "study_decks", "presentations", "podcasts", "mind_maps", "plans", "mini_apps", "notes", "reading"]
        for dir in dirs {
            let path = baseDirectory.appendingPathComponent(dir, isDirectory: true)
            try? fileManager.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }

    // MARK: - Compression

    private nonisolated static func compressData(_ data: Data) -> Data? {
        let destinationBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
        defer { destinationBuffer.deallocate() }

        let compressedSize = data.withUnsafeBytes { sourcePtr -> Int in
            guard let baseAddress = sourcePtr.baseAddress else { return 0 }
            return compression_encode_buffer(
                destinationBuffer, data.count,
                baseAddress.assumingMemoryBound(to: UInt8.self), data.count,
                nil, COMPRESSION_ZLIB
            )
        }

        guard compressedSize > 0 else { return nil }
        return Data(bytes: destinationBuffer, count: compressedSize)
    }

    private nonisolated static func decompressData(_ data: Data) -> Data? {
        // Start at a multiple of the compressed size and grow on demand.
        // A fixed 10MB buffer used to be allocated for every read (even tiny
        // files) — and, worse, anything that decompressed past 10MB was
        // silently unloadable.
        var bufferSize = max(data.count * 4, 64 * 1024)
        let hardCap = 512 * 1024 * 1024

        while bufferSize <= hardCap {
            let destinationBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { destinationBuffer.deallocate() }

            let decompressedSize = data.withUnsafeBytes { sourcePtr -> Int in
                guard let baseAddress = sourcePtr.baseAddress else { return 0 }
                return compression_decode_buffer(
                    destinationBuffer, bufferSize,
                    baseAddress.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB
                )
            }

            guard decompressedSize > 0 else { return nil }
            // A full buffer means the output was probably truncated — retry bigger.
            if decompressedSize == bufferSize {
                bufferSize *= 4
                continue
            }
            return Data(bytes: destinationBuffer, count: decompressedSize)
        }
        Self.logger.error("Decompression exceeded the \(hardCap)-byte cap; refusing to load")
        return nil
    }

    /// Writes with atomic semantics and logs failures instead of dropping them.
    @discardableResult
    private func writeOrLog(_ data: Data, to url: URL) -> Bool {
        Self.writeOrLog(data, to: url)
    }

    @discardableResult
    private nonisolated static func writeOrLog(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            Self.logger.error("Failed to write \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            SaveFailureReporter.report(error)
            return false
        }
    }

    /// Writes the new copy, then removes the other format's copy — only once
    /// the write succeeded. Removing it regardless meant a failed write (disk
    /// full) deleted the last good copy of the conversation.
    private nonisolated static func writeWithCompression(_ data: Data, to url: URL) {
        let compressedURL = url.deletingPathExtension().appendingPathExtension("json.gz")
        if data.count > compressionThreshold, let compressed = compressData(data) {
            if writeOrLog(compressed, to: compressedURL) {
                try? FileManager.default.removeItem(at: url)
            }
        } else {
            if writeOrLog(data, to: url) {
                try? FileManager.default.removeItem(at: compressedURL)
            }
        }
    }

    private nonisolated static let writeTickets = KeyedLatestTicket<String>()

    /// Queues a conversation to be written; see `conversationWrites`.
    private func enqueueWrite(_ conversation: Conversation) {
        guard !conversation.isTemporary else { return }
        let url = conversationURL(for: conversation.id)
        let ticket = Self.writeTickets.issue(for: url.path)
        Self.conversationWrites.async {
            // Each save holds the whole chat, so one with a newer save of
            // the same file queued behind it (a long chat still being
            // written when it changes again) has nothing to add.
            guard Self.writeTickets.claimIfLatest(ticket, for: url.path) else { return }
            guard let data = try? JSONEncoder().encode(conversation) else {
                Self.logger.error("Couldn’t encode a conversation for saving")
                return
            }
            Self.writeWithCompression(data, to: url)
        }
    }

    /// Queues the removal of a conversation's file, plain or compressed.
    private func enqueueRemoval(of id: UUID) {
        let url = conversationURL(for: id)
        Self.conversationWrites.async {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("json.gz"))
        }
    }

    // MARK: - Conversations

    /// The stored copy of a conversation. Sidebar actions (pin, archive, tag,
    /// move) receive the copy the row was drawn with; saving that whole copy
    /// back could roll back an answer that streamed in since, so they change
    /// the stored one instead. Falls back to the given copy if it isn't stored.
    func stored(_ conversation: Conversation) -> Conversation {
        self.conversation(withID: conversation.id) ?? conversation
    }

    func saveConversation(_ conversation: Conversation) {
        // Stamp the current profile onto unstamped conversations so they
        // belong to the signed-in user. Existing stamped conversations
        // stay with their original owner.
        var stamped = conversation
        if stamped.profileID == nil,
           let raw = defaults.string(forKey: "activeProfileID"),
           let uuid = UUID(uuidString: raw) {
            stamped.profileID = uuid
        }
        stamped = inAListThatExists(stamped)
        if let index = place(of: stamped.id) {
            // Kept while an answer was coming in, it stays kept: the answer
            // is saved with the copy it began from.
            if !conversations[index].isTemporary { stamped.isTemporary = false }
            // The rolling summary stands in for the oldest messages. If an
            // edit, delete, merge or branch switch changed any of them, it
            // describes a conversation that no longer exists — drop it and
            // let the next answer rebuild it.
            if stamped.summarizedMessageCount > 0,
               !Conversation.sharePrefix(conversations[index].messages, stamped.messages,
                                         count: stamped.summarizedMessageCount) {
                stamped.contextSummary = nil
                stamped.summarizedMessageCount = 0
            }
            conversations[index] = stamped
        } else {
            conversations.insert(stamped, at: 0)
            deletedChatIDs.remove(stamped.id)
            forgetUnsent([stamped.id])
        }

        enqueueWrite(stamped)
    }

    /// The chat under its tool's present name, and out of a tool or project
    /// that's gone: named by it alone, the chat was in no list at all.
    func inAListThatExists(_ conversation: Conversation) -> Conversation {
        var conversation = conversation
        if let toolID = conversation.customToolID, let renamed = renamedTools[toolID] {
            conversation.customToolID = renamed
        }
        if let toolID = conversation.customToolID, deletedTools.contains(toolID) { conversation.customToolID = nil }
        if let projectID = conversation.projectID, deletedProjects.contains(projectID) { conversation.projectID = nil }
        return conversation
    }

    /// One-time migration: when the user creates their first profile, claim
    /// any orphan conversations (profileID == nil) for it. Subsequent
    /// profiles start fresh.
    func claimOrphanConversations(forProfile profileID: UUID) {
        var changed = 0
        for (idx, convo) in conversations.enumerated() where convo.profileID == nil {
            var updated = convo
            updated.profileID = profileID
            conversations[idx] = updated
            enqueueWrite(updated)
            changed += 1
        }
        if changed > 0 {
            Self.logger.info("Migrated \(changed) orphan conversation(s) to the active profile")
        }
    }

    /// Where a chat's unsent text is kept until it's sent.
    nonisolated static func draftKey(for conversationID: UUID) -> String {
        "draft_\(conversationID.uuidString)"
    }

    /// Where files waiting in a chat's message box are kept until it's sent.
    nonisolated static func draftAttachmentsKey(for conversationID: UUID) -> String {
        "draft_attachments_\(conversationID.uuidString)"
    }

    /// Whether the files waiting there are to be read to the end.
    nonisolated static func draftReadsAllKey(for conversationID: UUID) -> String {
        "draft_reads_all_\(conversationID.uuidString)"
    }

    /// Where a picture waiting in a chat's message box is kept until it's sent.
    nonisolated static func draftImageKey(for conversationID: UUID) -> String {
        "draft_image_\(conversationID.uuidString)"
    }

    func setUnsentChats(_ chats: [Conversation]) {
        unsentChats = chats
        if chats.isEmpty {
            defaults.removeObject(forKey: Self.unsentChatsKey)
        } else {
            defaults.set(try? JSONEncoder().encode(chats), forKey: Self.unsentChatsKey)
        }
    }

    private func deleteUnsentChats(ownedBy profileID: UUID) {
        for chat in unsentChats where chat.profileID == profileID { discardUnsent(chat.id) }
    }

    func removeDraft(of id: UUID) {
        for key in Self.draftKeys(for: id) { defaults.removeObject(forKey: key) }
    }

    /// Removes what was left unsent in chats that no longer exist, and that
    /// aren't new ones waiting to be gone on with.
    private func forgetOrphanedDrafts() {
        // Not by the loaded chats alone: one that couldn't be read this time
        // still has its file.
        let files = (try? fileManager.contentsOfDirectory(atPath: baseDirectory.appendingPathComponent("conversations").path)) ?? []
        let known = Set(files.map { $0.prefix(36).uppercased() }).union(conversations.map(\.id.uuidString))
            .union(unsentChats.map(\.id.uuidString))
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("draft_") {
            let id = key.suffix(36).uppercased()
            if UUID(uuidString: id) != nil, !known.contains(id) { defaults.removeObject(forKey: key) }
        }
    }

    /// Deletes a chat. With `undoable`, it's kept in `recentlyDeleted` until
    /// the next delete or `forgetRecentlyDeleted()`, for `undoDelete()`.
    func deleteConversation(_ conversation: Conversation, undoable: Bool = false) {
        deleteConversations([conversation], undoable: undoable)
    }

    /// Deletes several chats at once; with `undoable`, one Undo brings them
    /// all back.
    func deleteConversations(_ doomed: [Conversation], undoable: Bool = false) {
        guard !doomed.isEmpty else { return }
        let ids = Set(doomed.map(\.id))
        if undoable {
            let kept = doomed.map { conversation in
                DeletedConversation(
                    conversation: stored(conversation),
                    draft: defaults.object(forKey: Self.draftKey(for: conversation.id)),
                    draftAttachments: defaults.object(forKey: Self.draftAttachmentsKey(for: conversation.id)),
                    draftImage: defaults.object(forKey: Self.draftImageKey(for: conversation.id))
                )
            }
            recentlyDeleted = kept[0]
            recentlyDeleted?.others = Array(kept.dropFirst())
        } else if let deleted = recentlyDeleted, ids.contains(deleted.id) {
            recentlyDeleted = nil
        }
        conversations.removeAll { ids.contains($0.id) }
        deletedChatIDs.formUnion(ids)
        for id in ids {
            // Unsent text typed into a deleted chat shouldn't outlive it.
            removeDraft(of: id)
            enqueueRemoval(of: id)
        }

        // Deleting a chat must also delete what the memory index remembers of
        // it — otherwise "deleted" conversations would keep resurfacing.
        Task { @MainActor in
            ChatMemoryStore.shared.forget(conversationIDs: ids)
        }
        onConversationsDeleted?(doomed.map(\.id))
    }

    /// Brings back what was last deleted with `undoable`, with its drafts, and
    /// lets memory index it again. Returns the ID of the (first) chat.
    @discardableResult
    func undoDelete() -> UUID? {
        guard let deleted = recentlyDeleted else { return nil }
        recentlyDeleted = nil
        for one in [deleted] + deleted.others {
            let conversation = one.conversation
            restore(conversation)
            if let draft = one.draft {
                defaults.set(draft, forKey: Self.draftKey(for: conversation.id))
            }
            if let attachments = one.draftAttachments {
                defaults.set(attachments, forKey: Self.draftAttachmentsKey(for: conversation.id))
            }
            if let image = one.draftImage {
                defaults.set(image, forKey: Self.draftImageKey(for: conversation.id))
            }
        }
        return deleted.id
    }

    /// Lets go of the chat Undo could bring back.
    func forgetRecentlyDeleted() {
        recentlyDeleted = nil
    }

    /// Imports a JSON file produced by either `Export All` (an array of conversations)
    /// or a single-conversation export. Returns the number of conversations that
    /// were added or merged. Duplicates (same `id`) are merged: the existing one
    /// is replaced only if the incoming `updatedAt` is newer.
    @discardableResult
    func importConversations(from data: Data) -> Int {
        ExportedList<Conversation>(data).map { importConversations($0.items) } ?? 0
    }

    @discardableResult
    func importConversations(_ imported: [Conversation]) -> Int {
        var added = 0
        let me = activeProfileID()
        // Years of chats from another app come in thousands: looked up here,
        // and put in the list together, as going through the list for each
        // one held up the app.
        let places = Dictionary(conversations.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var new: [Conversation] = []
        var newPlaces: [UUID: Int] = [:]
        func add(_ chat: Conversation) {
            var chat = chat
            chat.profileID = me
            newPlaces[chat.id] = new.count
            new.append(chat)
            added += 1
        }
        for var incoming in imported {
            // From another Mac, or a tool or project since deleted: under a
            // heading that isn't here, a chat was in no list at all.
            if let projectID = incoming.projectID, !projectsForActiveProfile.contains(where: { $0.id == projectID }) {
                incoming.projectID = nil
            }
            if let toolID = incoming.customToolID, !customTools.contains(where: { $0.id == toolID }) {
                incoming.customToolID = nil
            }
            if let me, let place = places[incoming.id], let owner = conversations[place].profileID, owner != me {
                // The chat is here already, in someone else's profile. The
                // import used to go into theirs, and "Imported 1" showed
                // nothing; it's a chat of the importer's own instead, once.
                let messageIDs = incoming.messages.map(\.id)
                func isMine(_ chat: Conversation) -> Bool { chat.profileID == me && chat.messages.map(\.id) == messageIDs }
                guard !conversations.contains(where: isMine), !new.contains(where: isMine) else { continue }
                var copy = incoming.copy()
                copy.title = incoming.title
                copy.updatedAt = incoming.updatedAt
                add(copy)
            } else if let place = newPlaces[incoming.id] {
                // Twice in what was picked, as in two exports: the newer.
                if incoming.updatedAt > new[place].updatedAt {
                    incoming.profileID = me
                    new[place] = incoming
                }
            } else if let existingIndex = places[incoming.id] {
                if incoming.updatedAt > conversations[existingIndex].updatedAt {
                    incoming.profileID = conversations[existingIndex].profileID
                    conversations[existingIndex] = incoming
                    saveConversation(incoming)
                    added += 1
                }
            } else {
                // A new chat joins the profile importing it (saving stamps
                // unowned conversations). Keeping its old owner left a chat
                // from another Mac, or from another profile here, invisible
                // to whoever imported it.
                add(incoming)
            }
        }
        conversations.insert(contentsOf: new.reversed(), at: 0)
        deletedChatIDs.subtract(new.map(\.id))
        new.forEach(enqueueWrite)
        return added
    }

    func deleteAllConversations() {
        recentlyDeleted = nil
        let deletedIDs = conversations.map(\.id)
        conversations.removeAll()
        deletedChatIDs.formUnion(deletedIDs)
        setUnsentChats([])
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("draft_") {
            defaults.removeObject(forKey: key)
        }

        let dir = baseDirectory.appendingPathComponent("conversations")
        Self.conversationWrites.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }

        // As with a single delete, what memory remembers goes too. It used to
        // survive, so wiped conversations kept being recalled into new chats.
        Task { @MainActor in
            ChatMemoryStore.shared.forgetEverything()
        }
        onConversationsDeleted?(deletedIDs)
    }

    /// Deletes every chat a profile owns, archived ones too, for when the
    /// profile itself goes. Returns how many went.
    @discardableResult
    func deleteConversations(ownedBy profileID: UUID) -> Int {
        let owned = conversations.filter { $0.profileID == profileID }
        if let deleted = recentlyDeleted, deleted.conversation.profileID == profileID {
            recentlyDeleted = nil
        }
        deleteConversations(owned)
        return owned.count
    }

    /// How many chats a profile owns, archived ones too.
    func conversationCount(ownedBy profileID: UUID) -> Int {
        conversations.filter { $0.profileID == profileID }.count
    }

    func conversationsForSelection(_ selection: SidebarSelection, includeArchived: Bool = false, tag: String? = nil) -> [Conversation] {
        // Pinned conversations always sort first; within each group, sort by updatedAt.
        ownConversations(pinnedFirst: true) {
            (includeArchived || !$0.isArchived) && (tag.map($0.tags.contains) ?? true) && Self.isListed($0, under: selection)
        }
    }

    /// The active profile's chats that fit, newest first. Hides those owned
    /// by other profiles; orphans (profileID == nil) are visible only when
    /// there's no active profile, and get claimed on first profile creation.
    ///
    /// Goes through them once and sorts their places: with a long history,
    /// copying whole chats from one list to the next held up every click.
    private func ownConversations(pinnedFirst: Bool = false, where fits: (Conversation) -> Bool) -> [Conversation] {
        let activeID = activeProfileID()
        let all = conversations
        var found: [(place: Int, isPinned: Bool, updatedAt: Date)] = []
        for place in all.indices
        where all[place].profileID == activeID && !all[place].messages.isEmpty && fits(all[place]) {
            found.append((place, pinnedFirst && all[place].isPinned, all[place].updatedAt))
        }
        found.sort { $0.isPinned != $1.isPinned ? $0.isPinned : $0.updatedAt > $1.updatedAt }
        return found.map { all[$0.place] }
    }

    private static func isListed(_ conversation: Conversation, under selection: SidebarSelection) -> Bool {
        switch selection {
        case .chat:
            // Loose chats only — project conversations live under their project.
            conversation.toolType == .chat && conversation.customToolID == nil && conversation.projectID == nil
        case .customTool(let id):
            conversation.toolType == .chat && conversation.customToolID == id && conversation.projectID == nil
        case .project(let id):
            conversation.projectID == id
        }
    }

    /// How many chats the sidebar lists under a project. Counted rather than
    /// listed and sorted: it's asked for each project on every redraw.
    func conversationCount(inProject projectID: UUID) -> Int {
        let activeID = activeProfileID()
        return conversations.reduce(0) { count, conversation in
            conversation.projectID == projectID && conversation.profileID == activeID
                && !conversation.isArchived && !conversation.messages.isEmpty ? count + 1 : count
        }
    }

    /// Every conversation the active profile can see, newest first, regardless
    /// of which tool or project it belongs to.
    ///
    /// `conversationsForSelection` deliberately scopes to one sidebar section;
    /// the tab layout needs the flat list — a tab strip spans projects and
    /// tools, and so do its history menu and tab picker.
    func conversationsForActiveProfile(includeArchived: Bool = false) -> [Conversation] {
        ownConversations { includeArchived || !$0.isArchived }
    }

    /// A saved chat by its id.
    ///
    /// A chat's view asks for its chat with every little thing it draws.
    /// Going through the history for it, each chat copied on the way, was a
    /// quarter of what it took to open one with 1,500 saved.
    func conversation(withID id: UUID?) -> Conversation? {
        guard let id, let place = place(of: id) else { return nil }
        return conversations[place]
    }

    func hasConversation(_ id: UUID?) -> Bool {
        id.flatMap(place(of:)) != nil
    }

    private func place(of id: UUID) -> Int? {
        // Read in any case: a view that found nothing is drawn again when
        // there's something.
        let all = conversations
        // A saved chat stays where it is, so what's known mostly still holds.
        if let place = places[id], all.indices.contains(place), all[place].id == id { return place }
        guard !placesAreCurrent else { return nil }
        places = [:]
        places.reserveCapacity(all.count)
        for place in all.indices.reversed() { places[all[place].id] = place }
        placesAreCurrent = true
        return places[id]
    }

    /// Whether a saved chat is the signed-in profile's, as the sidebar
    /// decides it.
    func belongsToActiveProfile(_ id: UUID) -> Bool {
        guard let conversation = self.conversation(withID: id) else { return false }
        return conversation.profileID == activeProfileID()
    }

    private func activeProfileID() -> UUID? {
        guard let raw = defaults.string(forKey: "activeProfileID") else { return nil }
        return UUID(uuidString: raw)
    }

    /// Returns archived conversations for the given selection.
    func archivedConversations(for selection: SidebarSelection) -> [Conversation] {
        ownConversations { $0.isArchived && Self.isListed($0, under: selection) }
    }

    /// Merges `source` into `target`, then deletes source. The combined
    /// message list is ordered by timestamp so the merged history reads
    /// chronologically even when the source conversation is the older one.
    /// (Swift's sort is stable, so same-timestamp messages keep their order.)
    ///
    /// Works on the stored copies: the sidebar hands over the ones its rows
    /// were drawn with, which can be missing an answer that came in since.
    /// Returns what `undoMerge` needs to put both back.
    @discardableResult
    func mergeConversation(_ source: Conversation, into target: Conversation) -> MergeUndo? {
        guard source.id != target.id else { return nil }
        let source = stored(source)
        let target = stored(target)
        var merged = target
        merged.messages = (target.messages + source.messages).sorted { $0.timestamp < $1.timestamp }
        merged.updatedAt = Date()
        // Merging deletes the source, so a saved one mustn't end up in a
        // chat that goes away.
        merged.isTemporary = target.isTemporary && source.isTemporary
        saveConversation(merged)
        // What was typed in the source but not sent goes along, unless the
        // target has something waiting of its own. It used to be lost.
        let movesDraft = !hasDraft(target.id) && hasDraft(source.id)
        if movesDraft { moveDraft(from: source.id, to: target.id) }
        deleteConversation(source)
        return MergeUndo(source: source, target: target, mergedMessageIDs: merged.messages.map(\.id), movedDraft: movesDraft)
    }

    private static func draftKeys(for id: UUID) -> [String] {
        [draftKey(for: id), draftAttachmentsKey(for: id), draftImageKey(for: id), draftReadsAllKey(for: id)]
    }

    func hasDraft(_ id: UUID) -> Bool {
        Self.draftKeys(for: id).contains { defaults.object(forKey: $0) != nil }
    }

    private func moveDraft(from source: UUID, to target: UUID) {
        for (old, new) in zip(Self.draftKeys(for: source), Self.draftKeys(for: target)) {
            guard let value = defaults.object(forKey: old) else { continue }
            defaults.set(value, forKey: new)
            defaults.removeObject(forKey: old)
        }
    }

    /// The two chats as they were before a merge.
    nonisolated struct MergeUndo {
        let source: Conversation
        let target: Conversation
        let mergedMessageIDs: [UUID]
        /// Whether the source's unsent message went to the target.
        var movedDraft = false
    }

    /// Splits a merge back into its two chats — unless the merged chat has
    /// changed since, when putting it back would lose what was added.
    /// Returns whether it did.
    @discardableResult
    func undoMerge(_ undo: MergeUndo) -> Bool {
        guard let merged = conversations.first(where: { $0.id == undo.target.id }),
              merged.messages.map(\.id) == undo.mergedMessageIDs,
              !conversations.contains(where: { $0.id == undo.source.id }) else { return false }
        restore(undo.target)
        restore(undo.source)
        if undo.movedDraft { moveDraft(from: undo.target.id, to: undo.source.id) }
        return true
    }

    /// Saves a chat back as it was and lets memory index it again.
    private func restore(_ conversation: Conversation) {
        saveConversation(conversation)
        Task { @MainActor in
            await ChatMemoryStore.shared.indexConversation(conversation)
        }
    }

    // MARK: - Tags

    /// Every tag in use by the active profile, sorted — drives the filter bar.
    var allTags: [String] {
        let activeID = activeProfileID()
        let all = conversations
        if let knownTags, knownTags.profile == activeID { return knownTags.tags }
        var found = Set<String>()
        for place in all.indices where !all[place].tags.isEmpty && all[place].profileID == activeID {
            found.formUnion(all[place].tags)
        }
        let tags = found.sorted()
        knownTags = (activeID, tags)
        return tags
    }

    /// Replaces a conversation's tags, normalising as it goes: trimmed,
    /// lowercased, de-duplicated, and order-stable. Normalising on write means
    /// "Work", "work", and " work " are one tag rather than three that look
    /// identical in the sidebar.
    func setTags(_ tags: [String], for conversation: Conversation) {
        var seen = Set<String>()
        let normalized = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }

        var updated = stored(conversation)
        updated.tags = normalized
        saveConversation(updated)
    }

    func addTag(_ tag: String, to conversation: Conversation) {
        setTags(stored(conversation).tags + [tag], for: conversation)
    }

    func removeTag(_ tag: String, from conversation: Conversation) {
        setTags(stored(conversation).tags.filter { $0 != tag.lowercased() }, for: conversation)
    }

    /// Takes a tag off every chat of the active profile. Tags are each
    /// profile's own: another profile's chats keep theirs.
    func deleteTagEverywhere(_ tag: String) {
        let target = tag.lowercased()
        for conversation in conversationsTagged(target) {
            removeTag(target, from: conversation)
        }
    }

    /// How many of the active profile's chats, archived ones too, carry a tag.
    func conversationCount(taggedWith tag: String) -> Int {
        conversationsTagged(tag.lowercased()).count
    }

    private func conversationsTagged(_ tag: String) -> [Conversation] {
        let activeID = activeProfileID()
        return conversations.filter { convo in
            convo.tags.contains(tag) && convo.profileID == activeID
        }
    }

    /// Saves a copy of a chat — all of it, or up to and including one
    /// message — and returns it.
    @discardableResult
    func duplicateConversation(_ conversation: Conversation, through messageID: UUID? = nil) -> Conversation {
        let copy = stored(conversation).copy(through: messageID)
        saveConversation(copy)
        return copy
    }

    /// Gives a chat the name the user chose. A blank name changes nothing.
    func renameConversation(_ conversation: Conversation, to title: String) {
        guard let name = Conversation.chosenName(title) else { return }
        var updated = stored(conversation)
        updated.title = name
        saveConversation(updated)
    }

    /// Saves a temporary chat after all, from here on like any other.
    func keepConversation(_ conversation: Conversation) {
        var updated = stored(conversation)
        updated.isTemporary = false
        restore(updated)
    }

    func togglePin(_ conversation: Conversation) {
        var updated = stored(conversation)
        updated.isPinned.toggle()
        saveConversation(updated)
    }

    func toggleArchive(_ conversation: Conversation) {
        var updated = stored(conversation)
        updated.isArchived.toggle()
        // Unpinning while archiving keeps the sidebar clean
        if updated.isArchived { updated.isPinned = false }
        saveConversation(updated)
    }

    /// Archives the chats, or takes them all out of the archive.
    func setArchived(_ archived: Bool, for chosen: [Conversation]) {
        for conversation in chosen where stored(conversation).isArchived != archived { toggleArchive(conversation) }
    }

    func setPinned(_ pinned: Bool, for chosen: [Conversation]) {
        for conversation in chosen where stored(conversation).isPinned != pinned { togglePin(conversation) }
    }

    // MARK: - Pagination

    func conversationsPage(_ page: Int, for selection: SidebarSelection) -> [Conversation] {
        let all = conversationsForSelection(selection)
        let start = page * pageSize
        guard start < all.count else { return [] }
        let end = min(start + pageSize, all.count)
        return Array(all[start..<end])
    }

    var totalConversationCount: Int { conversations.count }

    // MARK: - Search

    func searchConversations(query: String) -> [Conversation] {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !terms.isEmpty else { return [] }

        let activeID = activeProfileID()
        // Read even when the last search is reused: it's what has the view
        // drawn again when a chat changes.
        let conversations = self.conversations
        if let lastSearch, lastSearch.terms == terms, lastSearch.profile == activeID {
            return lastSearch.found
        }
        // Search must stay within the active profile — otherwise profile A
        // could surface profile B's chats. Mirrors conversationsForSelection.
        // Checked first: it's cheap, and other profiles' messages needn't
        // be searched at all.
        let candidates = conversations.filter { $0.profileID == activeID }
        let found = Self.matching(candidates, terms: terms)
            .sorted { $0.updatedAt > $1.updatedAt }
        lastSearch = (terms, activeID, found)
        return found
    }

    /// The conversations whose title or messages hold every term. It runs on
    /// every keystroke in the sidebar's search, over every message, so a
    /// long history is searched on all cores.
    nonisolated static func matching(_ conversations: [Conversation], terms: [String]) -> [Conversation] {
        let terms = terms.map(spellings(of:))
        guard conversations.count > 64 else {
            return conversations.filter { matches($0, terms: terms) }
        }
        let hits = SearchHits(count: conversations.count)
        DispatchQueue.concurrentPerform(iterations: conversations.count) { index in
            if matches(conversations[index], terms: terms) { hits.mark(index) }
        }
        return hits.indices.map { conversations[$0] }
    }

    /// A word as typed, and with its apostrophe the other way: names and
    /// answers have "it’s", and the keyboard types "it's".
    nonisolated static func spellings(of term: String) -> [String] {
        let straight = term.replacingOccurrences(of: "\u{2019}", with: "'")
        guard straight.contains("'") else { return [term] }
        return [straight, straight.replacingOccurrences(of: "'", with: "\u{2019}")]
    }

    /// Which conversations matched, marked from many threads at once.
    private nonisolated final class SearchHits: @unchecked Sendable {
        private var matched: [Bool]
        private let lock = NSLock()

        init(count: Int) { matched = Array(repeating: false, count: count) }

        func mark(_ index: Int) {
            lock.lock()
            matched[index] = true
            lock.unlock()
        }

        var indices: [Int] {
            lock.lock()
            defer { lock.unlock() }
            return matched.indices.filter { matched[$0] }
        }
    }

    /// Returns a short snippet around the first query match within a conversation's
    /// message text. Returns nil when no message contains any of the terms (e.g. title-only matches).
    func searchSnippet(for conversation: Conversation, query: String) -> String? {
        // Only the first word was looked for, so when the title was what held
        // it, nothing showed where the other words were found.
        for term in query.split(whereSeparator: \.isWhitespace) {
            for spelling in Self.spellings(of: String(term)) {
                if let snippet = snippet(around: spelling, in: conversation) { return snippet }
            }
        }
        return nil
    }

    private func snippet(around term: String, in conversation: Conversation) -> String? {
        for message in conversation.messages {
            let content = message.content
            // Found in the text itself, the way `matches` compares. Offsets measured in a lowercased copy were
            // applied to the original, and lowercasing can change a string's
            // length — enough to step past its end and crash.
            guard let range = PlainSearch.range(of: term, in: content) else { continue }
            let radius = 40
            var start = content.index(range.lowerBound, offsetBy: -radius, limitedBy: content.startIndex)
                ?? content.startIndex
            // From the start of a line just before it, so the line's own
            // marks ("- [x] ", "## ") aren't cut in half and left showing.
            let near = content.index(start, offsetBy: -8, limitedBy: content.startIndex) ?? content.startIndex
            if near == content.startIndex {
                start = near
            } else if let newline = content[near..<start].lastIndex(of: "\n") {
                start = content.index(after: newline)
            }
            let end = content.index(range.upperBound, offsetBy: radius, limitedBy: content.endIndex)
                ?? content.endIndex
            let prefix = start > content.startIndex ? "…" : ""
            let suffix = end < content.endIndex ? "…" : ""
            // Read as the chat shows it: "**Kyoto**" without its asterisks,
            // and lists, headings and quotes without their marks, which ran
            // together as "- [ ] Send it > A quoted remark".
            var source = String(content[start..<end])
            // A table's cells, which read "| Small | $4.00 | |:--|--:|".
            if content[content.lineRange(for: range)].drop(while: \.isWhitespace).first == "|" {
                source = source
                    .replacingOccurrences(of: #"\s*\|(?:[\s|]*:?-+:?\s*\|)*[\s|]*"#, with: " · ", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
            }
            var excerpt = MarkdownPlainText.oneLine(source, limit: .max)
            // What was found can be a mark itself, such as a block's language.
            if PlainSearch.range(of: term, in: excerpt) == nil {
                excerpt = source.replacingOccurrences(of: "\n", with: " ")
            }
            return prefix + excerpt.trimmingCharacters(in: .whitespaces) + suffix
        }
        return nil
    }

    /// Whether every term appears somewhere in the conversation's title or
    /// messages.
    ///
    /// Matching runs against the live messages instead of a prebuilt index.
    /// The old index kept a lowercased copy of every message of every
    /// conversation permanently in memory — a full second copy of the user's
    /// history — and searching it still took ~420ms across a heavy library.
    ///
    /// A word typed without accents is looked for by `PlainSearch`, which
    /// finds "café" for "cafe". For the others,
    /// `localizedCaseInsensitiveContains` is measurably the fastest option:
    /// ~130ms for the same corpus, against ~2.3s for `range(of:options:)`
    /// with case and diacritic folding.
    nonisolated private static func matches(_ conversation: Conversation, terms: [[String]]) -> Bool {
        terms.allSatisfy { spellings in
            spellings.contains { term in
                holds(conversation.title, term) || conversation.messages.contains { holds($0.content, term) }
            }
        }
    }

    nonisolated private static func holds(_ text: String, _ term: String) -> Bool {
        PlainSearch.contains(term, in: text) ?? text.localizedCaseInsensitiveContains(term)
    }

    // MARK: - Focus Sessions

    /// The signed-in profile's focus sessions, and those from before
    /// profiles kept them apart.
    var focusSessionsForActiveProfile: [FocusSession] {
        let profile = activeProfileID()
        return focusSessions.filter { $0.profileID == nil || $0.profileID == profile }
    }

    func deleteFocusSessions(ownedBy profileID: UUID) {
        let owned = focusSessions.filter { $0.profileID == profileID }
        guard !owned.isEmpty else { return }
        focusSessions.removeAll { $0.profileID == profileID }
        let dir = baseDirectory.appendingPathComponent("focus_sessions")
        for session in owned {
            try? fileManager.removeItem(at: dir.appendingPathComponent("\(session.id.uuidString).json"))
        }
    }

    /// For a session being started now.
    var activeProfileIDForNewItems: UUID? { activeProfileID() }

    func saveFocusSession(_ session: FocusSession) {
        if let index = focusSessions.firstIndex(where: { $0.id == session.id }) {
            focusSessions[index] = session
        } else {
            focusSessions.insert(session, at: 0)
        }

        let url = baseDirectory
            .appendingPathComponent("focus_sessions")
            .appendingPathComponent("\(session.id.uuidString).json")

        if let data = try? JSONEncoder().encode(session) {
            writeOrLog(data, to: url)
        }
    }

    // MARK: - Bulk Loading

    private func loadAll() {
        let allConversations: [Conversation] = loadConversations()

        self.conversations = allConversations.filter { conversation in
            if conversation.messages.isEmpty {
                enqueueRemoval(of: conversation.id)
                return false
            }
            return true
        }

        focusSessions = loadItems(from: "focus_sessions")
        customTools = Self.sortedByName(loadItems(from: "custom_tools"))
        agents = loadItems(from: "agents")
        agents.sort { $0.createdAt < $1.createdAt }
        promptSnippets = loadItems(from: "prompt_snippets")
        promptSnippets.sort { $0.createdAt < $1.createdAt }
        projects = loadItems(from: "projects")
        projects.sort { $0.createdAt < $1.createdAt }
        freeChatsOfDeletedLists()
        pipelines = loadItems(from: "pipelines")
        pipelines.sort { $0.createdAt < $1.createdAt }
        studyDecks = loadItems(from: "study_decks")
        studyDecks.sort { $0.createdAt > $1.createdAt }
        presentations = loadItems(from: "presentations")
        presentations.sort { $0.createdAt > $1.createdAt }
        podcasts = loadItems(from: "podcasts")
        podcasts.sort { $0.createdAt > $1.createdAt }
        readingBooks = loadItems(from: "reading")
        mindMaps = loadItems(from: "mind_maps")
        mindMaps.sort { $0.createdAt > $1.createdAt }
        plans = loadItems(from: "plans")
        plans.sort { $0.createdAt > $1.createdAt }
        miniApps = loadItems(from: "mini_apps")
        miniApps.sort { $0.createdAt > $1.createdAt }
        notes = loadItems(from: "notes")
        unsentChats = savedUnsentChats()
        // The settings a test host has are the real ones, its chats aren't.
        if !AppFolder.isUnderTest || defaults !== UserDefaults.standard { forgetOrphanedDrafts() }
    }

    private func loadConversations() -> [Conversation] {
        Self.loadConversations(in: baseDirectory.appendingPathComponent("conversations"))
    }

    /// Every saved conversation, read and decoded on all cores: at launch
    /// with a long history this was most of the wait, one file at a time.
    /// In the folder's order; unreadable files are skipped.
    nonisolated static func loadConversations(in directory: URL) -> [Conversation] {
        // Not before what's still being saved has landed.
        waitForPendingSaves()
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        let urls = files.filter { $0.pathExtension == "json" || $0.lastPathComponent.hasSuffix(".json.gz") }
        let results = LoadedConversations(count: urls.count)
        DispatchQueue.concurrentPerform(iterations: urls.count) { index in
            results.set(loadConversation(at: urls[index]), at: index)
        }
        return eachOnce(results.all, from: urls)
    }

    /// A long chat's file has another name than a short one's, and the old
    /// one is removed once the new one is written. With a force-quit in
    /// between both are there: the one saved last counts. The other goes with
    /// the chat's next save.
    private nonisolated static func eachOnce(_ loaded: [Conversation?], from urls: [URL]) -> [Conversation] {
        func saved(_ index: Int) -> Date {
            (try? urls[index].resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        var places: [UUID: Int] = [:]
        for (index, chat) in loaded.enumerated() {
            guard let id = chat?.id else { continue }
            if let other = places[id], saved(other) >= saved(index) { continue }
            places[id] = index
        }
        return loaded.enumerated().compactMap { index, chat in
            chat.flatMap { places[$0.id] == index ? $0 : nil }
        }
    }

    private nonisolated static func loadConversation(at url: URL) -> Conversation? {
        guard let stored = try? Data(contentsOf: url) else { return nil }
        let data = url.lastPathComponent.hasSuffix(".json.gz") ? decompressData(stored) : stored
        guard let data else { return nil }
        return try? JSONDecoder().decode(Conversation.self, from: data)
    }

    /// Slots filled from many threads at once, one each.
    private nonisolated final class LoadedConversations: @unchecked Sendable {
        private var slots: [Conversation?]
        private let lock = NSLock()

        init(count: Int) { slots = Array(repeating: nil, count: count) }

        func set(_ conversation: Conversation?, at index: Int) {
            lock.lock()
            slots[index] = conversation
            lock.unlock()
        }

        var all: [Conversation?] {
            lock.lock()
            defer { lock.unlock() }
            return slots
        }
    }

    private func loadItems<T: Decodable>(from directory: String) -> [T] {
        let dir = baseDirectory.appendingPathComponent(directory)
        guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }

        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> T? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(T.self, from: data)
            }
    }

    /// The space the files under `directory` take on disk, in bytes.
    nonisolated static func diskUsage(of directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    private func conversationURL(for id: UUID) -> URL {
        baseDirectory
            .appendingPathComponent("conversations")
            .appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Custom Tools

    func saveCustomTool(_ tool: CustomTool) {
        renamedTools[tool.id] = nil
        deletedTools.remove(tool.id)
        if let index = customTools.firstIndex(where: { $0.id == tool.id }) {
            customTools[index] = tool
        } else {
            customTools = Self.sortedByName(customTools + [tool])
        }

        let url = customToolURL(for: tool.id)
        if let data = try? JSONEncoder().encode(tool) {
            writeOrLog(data, to: url)
        }
    }

    /// Saves a tool under another name, taking its chats along. A name was
    /// for good: another one meant a new tool, without the chats.
    func renameCustomTool(_ old: CustomTool, to tool: CustomTool) {
        guard old.id != tool.id else { return saveCustomTool(tool) }
        // Gone before the new one is written: "editor" and "Editor" are the
        // same file on most Macs.
        try? fileManager.removeItem(at: customToolURL(for: old.id))
        // In one go, for the sidebar to see one become the other.
        customTools = Self.sortedByName(customTools.filter { $0.id != old.id && $0.id != tool.id } + [tool])
        saveCustomTool(tool)
        for (earlier, name) in renamedTools where name == old.id { renamedTools[earlier] = tool.id }
        renamedTools[old.id] = tool.id
        for conversation in conversations where conversation.customToolID == old.id {
            saveConversation(conversation)
        }
        if !unsentChats.isEmpty { setUnsentChats(unsentChats.map(inAListThatExists)) }
    }

    /// The tool that `gone` became, when `tools` differ from `before` by a
    /// new name only.
    static func newName(of gone: String, from before: [CustomTool], to tools: [CustomTool]) -> String? {
        let known = Set(before.map(\.id))
        let new = tools.filter { !known.contains($0.id) }
        return new.count == 1 && tools.count == before.count && !tools.contains { $0.id == gone } ? new[0].id : nil
    }

    /// Deletes a tool. Its chats aren't deleted: they become loose chats, as
    /// a project's do. They used to stay under the tool that was gone, where
    /// only a search could find them.
    func deleteCustomTool(_ tool: CustomTool) {
        customTools.removeAll { $0.id == tool.id }
        deletedTools.insert(tool.id)
        try? fileManager.removeItem(at: customToolURL(for: tool.id))

        for conversation in conversations where conversation.customToolID == tool.id {
            var freed = conversation
            freed.customToolID = nil
            saveConversation(freed)
        }
        if !unsentChats.isEmpty { setUnsentChats(unsentChats.map(inAListThatExists)) }
    }

    /// Brings back the chats of tools and projects that are gone, which
    /// earlier versions could leave under them. One whose file is there but
    /// can't be read keeps its chats.
    private func freeChatsOfDeletedLists() {
        let tools = Set(customTools.map(\.id))
        let known = Set(projects.map(\.id))
        // Each looked for once.
        var goneTools: [String: Bool] = [:]
        var goneProjects: [UUID: Bool] = [:]
        for index in conversations.indices {
            if let toolID = conversations[index].customToolID, !tools.contains(toolID) {
                let isGone = goneTools[toolID] ?? !fileManager.fileExists(atPath: customToolURL(for: toolID).path)
                goneTools[toolID] = isGone
                if isGone { conversations[index].customToolID = nil }
            }
            if let projectID = conversations[index].projectID, !known.contains(projectID) {
                let isGone = goneProjects[projectID] ?? !fileManager.fileExists(atPath: projectURL(for: projectID).path)
                goneProjects[projectID] = isGone
                if isGone { conversations[index].projectID = nil }
            }
        }
    }

    /// Where a tool is kept. It's named after the tool, and a name with a
    /// slash ("Q/A") pointed into a folder that doesn't exist, so the tool
    /// was gone at the next launch.
    private func customToolURL(for id: String) -> URL {
        baseDirectory
            .appendingPathComponent("custom_tools")
            .appendingPathComponent(id.replacingOccurrences(of: "/", with: "%2F") + ".json")
    }

    /// The order tools are listed in; as read from disk, it could change
    /// from one launch to the next.
    private static func sortedByName(_ tools: [CustomTool]) -> [CustomTool] {
        tools.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Agents

    func saveAgent(_ agent: Agent) {
        if let index = agents.firstIndex(where: { $0.id == agent.id }) {
            agents[index] = agent
        } else {
            agents.append(agent)
        }

        let url = agentURL(for: agent.id)
        if let data = try? JSONEncoder().encode(agent) {
            writeOrLog(data, to: url)
        }
    }

    func deleteAgent(_ agent: Agent) {
        agents.removeAll { $0.id == agent.id }
        try? fileManager.removeItem(at: agentURL(for: agent.id))
    }

    func agent(withID id: UUID?) -> Agent? {
        guard let id else { return nil }
        return agents.first { $0.id == id }
    }

    private func agentURL(for id: UUID) -> URL {
        baseDirectory
            .appendingPathComponent("agents")
            .appendingPathComponent("\(id.uuidString).json")
    }

    /// All agents as a pretty-printed JSON array, for sharing.
    func exportAgentsData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(agents)
    }

    /// Imports agents from a JSON export (an array or a single agent).
    /// Agents whose ID already exists are updated in place — so re-importing
    /// an edited export round-trips — and everything else is added.
    /// Returns how many agents were added or updated.
    @discardableResult
    func importAgents(from data: Data) -> Int {
        ExportedList<Agent>(data).map { importAgents($0.items) } ?? 0
    }

    @discardableResult
    func importAgents(_ imported: [Agent]) -> Int {
        for agent in imported {
            saveAgent(agent)
        }
        return imported.count
    }

    /// Who answers from a collection, to say so before it goes: "the House
    /// project and the Cook agent". Ungrouping its documents left them with
    /// nothing to find, and nothing said so.
    func readers(ofCollection name: String) -> String? {
        let using = projectsForActiveProfile
            .filter { $0.knowledgeCollections?.contains(name) == true }.map { "the \($0.name) project" }
        let asking = agents
            .filter { $0.useKnowledgeBase && $0.knowledgeCollections?.contains(name) == true }.map { "the \($0.name) agent" }
        let all = using + asking
        return all.isEmpty ? nil : all.formatted(.list(type: .and))
    }

    /// Points agents and projects that retrieve from a knowledge collection
    /// at its new name, so renaming it doesn't quietly cut them off.
    func renameKnowledgeCollection(_ old: String, to new: String) {
        for agent in agents where agent.knowledgeCollections?.contains(old) == true {
            var updated = agent
            updated.knowledgeCollections = KnowledgeBaseStore.renamingSubscription(updated.knowledgeCollections, from: old, to: new)
            saveAgent(updated)
        }
        for project in projects where project.knowledgeCollections?.contains(old) == true {
            var updated = project
            updated.knowledgeCollections = KnowledgeBaseStore.renamingSubscription(updated.knowledgeCollections, from: old, to: new)
            saveProject(updated)
        }
    }

    // MARK: - Projects

    /// The signed-in profile's projects, and those from before profiles
    /// kept them apart. Their names and standing instructions can be
    /// personal, and every profile used to see every one.
    var projectsForActiveProfile: [Project] {
        let profile = activeProfileID()
        return projects.filter { $0.profileID == nil || $0.profileID == profile }
    }

    func saveProject(_ project: Project) {
        var project = project
        deletedProjects.remove(project.id)
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            // A new project belongs to whoever made it.
            if project.profileID == nil { project.profileID = activeProfileID() }
            projects.append(project)
        }
        if let data = try? JSONEncoder().encode(project) {
            writeOrLog(data, to: projectURL(for: project.id))
        }
    }

    /// Deletes a project. Its conversations aren't deleted — they become
    /// loose conversations again (visible under Chat).
    func deleteProject(_ project: Project) {
        projects.removeAll { $0.id == project.id }
        deletedProjects.insert(project.id)
        try? fileManager.removeItem(at: projectURL(for: project.id))

        for conversation in conversations where conversation.projectID == project.id {
            var freed = conversation
            freed.projectID = nil
            saveConversation(freed)
        }
        if !unsentChats.isEmpty { setUnsentChats(unsentChats.map(inAListThatExists)) }
    }

    private func projectURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("projects").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Presentations

    var presentationsForActiveProfile: [Presentation] {
        let profile = activeProfileID()
        return presentations.filter { $0.profileID == profile }
    }

    func savePresentation(_ deck: Presentation) {
        var deck = deck
        if let index = presentations.firstIndex(where: { $0.id == deck.id }) {
            presentations[index] = deck
        } else {
            deck.profileID = activeProfileID()
            presentations.insert(deck, at: 0)
        }
        if let data = try? JSONEncoder().encode(deck) { writeOrLog(data, to: presentationURL(for: deck.id)) }
    }

    func deletePresentation(_ deck: Presentation) {
        presentations.removeAll { $0.id == deck.id }
        try? fileManager.removeItem(at: presentationURL(for: deck.id))
    }

    func deletePresentations(ownedBy profileID: UUID) {
        for deck in presentations where deck.profileID == profileID { deletePresentation(deck) }
    }

    private func presentationURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("presentations").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Podcasts

    var podcastsForActiveProfile: [Podcast] {
        let profile = activeProfileID()
        return podcasts.filter { $0.profileID == profile }
    }

    func savePodcast(_ podcast: Podcast) {
        var podcast = podcast
        if let index = podcasts.firstIndex(where: { $0.id == podcast.id }) {
            podcasts[index] = podcast
        } else {
            podcast.profileID = activeProfileID()
            podcasts.insert(podcast, at: 0)
        }
        if let data = try? JSONEncoder().encode(podcast) { writeOrLog(data, to: podcastURL(for: podcast.id)) }
    }

    /// Its sound goes with it.
    func deletePodcast(_ podcast: Podcast) {
        podcasts.removeAll { $0.id == podcast.id }
        try? fileManager.removeItem(at: podcastURL(for: podcast.id))
        PodcastSound.remove(podcast.id)
    }

    func deletePodcasts(ownedBy profileID: UUID) {
        for podcast in podcasts where podcast.profileID == profileID { deletePodcast(podcast) }
    }

    private func podcastURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("podcasts").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Mind maps

    var mindMapsForActiveProfile: [MindMap] {
        let profile = activeProfileID()
        return mindMaps.filter { $0.profileID == profile }
    }

    func saveMindMap(_ map: MindMap) {
        var map = map
        if let index = mindMaps.firstIndex(where: { $0.id == map.id }) {
            mindMaps[index] = map
        } else {
            map.profileID = activeProfileID()
            mindMaps.insert(map, at: 0)
        }
        if let data = try? JSONEncoder().encode(map) { writeOrLog(data, to: mindMapURL(for: map.id)) }
    }

    func deleteMindMap(_ map: MindMap) {
        mindMaps.removeAll { $0.id == map.id }
        try? fileManager.removeItem(at: mindMapURL(for: map.id))
    }

    func deleteMindMaps(ownedBy profileID: UUID) {
        for map in mindMaps where map.profileID == profileID { deleteMindMap(map) }
    }

    private func mindMapURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("mind_maps").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Plans

    /// What's done comes last.
    var plansForActiveProfile: [Plan] {
        let profile = activeProfileID()
        let own = plans.filter { $0.profileID == profile }
        return own.filter { $0.next != nil } + own.filter { $0.next == nil }
    }

    func savePlan(_ plan: Plan) {
        var plan = plan
        if let index = plans.firstIndex(where: { $0.id == plan.id }) {
            plans[index] = plan
        } else {
            plan.profileID = activeProfileID()
            plans.insert(plan, at: 0)
        }
        if let data = try? JSONEncoder().encode(plan) { writeOrLog(data, to: planURL(for: plan.id)) }
    }

    func deletePlan(_ plan: Plan) {
        plans.removeAll { $0.id == plan.id }
        try? fileManager.removeItem(at: planURL(for: plan.id))
    }

    func deletePlans(ownedBy profileID: UUID) {
        for plan in plans where plan.profileID == profileID { deletePlan(plan) }
    }

    private func planURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("plans").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Mini Apps

    var miniAppsForActiveProfile: [MiniApp] {
        let profile = activeProfileID()
        return miniApps.filter { $0.profileID == profile }
    }

    func saveMiniApp(_ app: MiniApp) {
        var app = app
        if let index = miniApps.firstIndex(where: { $0.id == app.id }) {
            miniApps[index] = app
        } else {
            app.profileID = activeProfileID()
            miniApps.insert(app, at: 0)
        }
        if let data = try? JSONEncoder().encode(app) { writeOrLog(data, to: miniAppURL(for: app.id)) }
    }

    /// Changes one as it is by now: its window may have kept something, or
    /// a change to it may have come, since it was last looked at.
    func updateMiniApp(_ id: UUID, _ change: (inout MiniApp) -> Void) {
        guard var app = miniApps.first(where: { $0.id == id }) else { return }
        change(&app)
        saveMiniApp(app)
    }

    func deleteMiniApp(_ app: MiniApp) {
        miniApps.removeAll { $0.id == app.id }
        try? fileManager.removeItem(at: miniAppURL(for: app.id))
    }

    func deleteMiniApps(ownedBy profileID: UUID) {
        for app in miniApps where app.profileID == profileID { deleteMiniApp(app) }
    }

    private func miniAppURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("mini_apps").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Reader

    /// The one opened last comes first.
    var readingBooksForActiveProfile: [ReadingBook] {
        let profile = activeProfileID()
        return readingBooks.filter { $0.profileID == profile }.sorted { $0.openedAt > $1.openedAt }
    }

    /// False when its text couldn't be written: without it there's nothing
    /// to read.
    func addReadingBook(_ book: ReadingBook, text: String) -> Bool {
        var book = book
        book.profileID = activeProfileID()
        do {
            try Data(text.utf8).write(to: readingTextURL(for: book.id), options: .atomic)
        } catch {
            return false
        }
        readingBooks.append(book)
        saveReadingBook(book)
        return true
    }

    /// A book already on the shelf with another text. False when that
    /// couldn't be written.
    func replaceReadingBook(_ book: ReadingBook, text: String) -> Bool {
        do {
            try Data(text.utf8).write(to: readingTextURL(for: book.id), options: .atomic)
        } catch {
            return false
        }
        saveReadingBook(book)
        return true
    }

    func readingText(of book: ReadingBook) -> String? {
        try? String(contentsOf: readingTextURL(for: book.id), encoding: .utf8)
    }

    /// Not one deleted meanwhile.
    func saveReadingBook(_ book: ReadingBook) {
        guard let index = readingBooks.firstIndex(where: { $0.id == book.id }) else { return }
        readingBooks[index] = book
        if let data = try? JSONEncoder().encode(book) { writeOrLog(data, to: readingURL(for: book.id)) }
    }

    func deleteReadingBook(_ book: ReadingBook) {
        readingBooks.removeAll { $0.id == book.id }
        try? fileManager.removeItem(at: readingURL(for: book.id))
        try? fileManager.removeItem(at: readingTextURL(for: book.id))
    }

    func deleteReadingBooks(ownedBy profileID: UUID) {
        for book in readingBooks where book.profileID == profileID { deleteReadingBook(book) }
    }

    private func readingURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("reading").appendingPathComponent("\(id.uuidString).json")
    }

    private func readingTextURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("reading").appendingPathComponent("\(id.uuidString).txt")
    }

    // MARK: - Notes

    var notesForActiveProfile: [Note] {
        let profile = activeProfileID()
        return notes.filter { $0.profileID == profile }
    }

    func saveNote(_ note: Note) {
        var note = note
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = note
        } else {
            note.profileID = activeProfileID()
            notes.append(note)
        }
        if let data = try? JSONEncoder().encode(note) { writeOrLog(data, to: noteURL(for: note.id)) }
    }

    /// Chats stop knowing it, too.
    func deleteNote(_ note: Note) {
        notes.removeAll { $0.id == note.id }
        try? fileManager.removeItem(at: noteURL(for: note.id))
        NotesDesk.shared.setInDocuments(false, note)
    }

    func deleteNotes(ownedBy profileID: UUID) {
        for note in notes where note.profileID == profileID { deleteNote(note) }
    }

    private func noteURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("notes").appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: - Study decks

    var decksForActiveProfile: [StudyDeck] {
        let profile = activeProfileID()
        return studyDecks.filter { $0.profileID == profile }
    }

    func saveDeck(_ deck: StudyDeck) {
        var deck = deck
        if let index = studyDecks.firstIndex(where: { $0.id == deck.id }) {
            studyDecks[index] = deck
        } else {
            deck.profileID = activeProfileID()
            studyDecks.insert(deck, at: 0)
        }
        if let data = try? JSONEncoder().encode(deck) { writeOrLog(data, to: deckURL(for: deck.id)) }
    }

    func deleteDeck(_ deck: StudyDeck) {
        studyDecks.removeAll { $0.id == deck.id }
        try? fileManager.removeItem(at: deckURL(for: deck.id))
    }

    func deleteDecks(ownedBy profileID: UUID) {
        for deck in studyDecks where deck.profileID == profileID { deleteDeck(deck) }
    }

    private func deckURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("study_decks").appendingPathComponent("\(id.uuidString).json")
    }

    func deleteProjects(ownedBy profileID: UUID) {
        for project in projects where project.profileID == profileID {
            deleteProject(project)
        }
    }

    /// Moves a conversation into a project, or back to the loose chats with
    /// nil. There was no way to do this: only a chat started inside a project
    /// ever belonged to one.
    func moveConversation(_ conversation: Conversation, toProject projectID: UUID?) {
        moveConversation(conversation, to: projectID.map(SidebarSelection.project) ?? .chat)
    }

    /// Moves a conversation to another list, and only there: one moved from a
    /// tool to a project was in both, and couldn't be taken out of its tool.
    func moveConversation(_ conversation: Conversation, to list: SidebarSelection) {
        var moved = stored(conversation)
        guard SidebarSelection(for: moved) != list else { return }
        moved.projectID = nil
        moved.customToolID = nil
        switch list {
        case .chat: break
        case .project(let id): moved.projectID = id
        case .customTool(let id): moved.customToolID = id
        }
        saveConversation(moved)
    }

    /// A chat, not saved yet, that asks `prompt` for a link or another app.
    /// They know agents, tools and projects by name, in any case; a name
    /// nothing has is left out, and the question is asked all the same.
    func newChat(
        asking prompt: String, title: String? = nil,
        agent: String? = nil, tool: String? = nil, project: String? = nil
    ) -> Conversation {
        func named<Item>(_ name: String?, in items: [Item], by itsName: (Item) -> String) -> Item? {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            return items.first { itsName($0) == name }
                ?? items.first { itsName($0).caseInsensitiveCompare(name) == .orderedSame }
        }
        var chat = Conversation(
            title: title ?? Conversation.provisionalTitle(from: prompt) ?? "New Conversation",
            messages: [ChatMessage(role: .user, content: prompt)],
            customToolID: named(tool, in: customTools, by: { $0.name })?.id,
            projectID: named(project, in: projectsForActiveProfile, by: { $0.name })?.id
        )
        if let agent = named(agent, in: agents, by: { $0.name }) {
            chat.agentID = agent.id
            chat.emoji = agent.emoji
        }
        return chat
    }

    /// Has a project or an agent answer from `collection`, which holds the
    /// files just added for it.
    func keep(_ collection: String, forOwner id: UUID) {
        func adding(_ own: [String]?) -> [String]? {
            own?.contains(collection) == true ? nil : (own ?? []) + [collection]
        }
        if var project = project(withID: id), let collections = adding(project.knowledgeCollections) {
            project.knowledgeCollections = collections
            saveProject(project)
        } else if var agent = agent(withID: id), let collections = adding(agent.knowledgeCollections) {
            agent.knowledgeCollections = collections
            agent.useKnowledgeBase = true
            saveAgent(agent)
        }
    }

    func project(withID id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    // MARK: - Pipelines

    func savePipeline(_ pipeline: AgentPipeline) {
        if let index = pipelines.firstIndex(where: { $0.id == pipeline.id }) {
            pipelines[index] = pipeline
        } else {
            pipelines.append(pipeline)
        }
        let url = baseDirectory
            .appendingPathComponent("pipelines")
            .appendingPathComponent("\(pipeline.id.uuidString).json")
        if let data = try? JSONEncoder().encode(pipeline) {
            writeOrLog(data, to: url)
        }
    }

    func deletePipeline(_ pipeline: AgentPipeline) {
        pipelines.removeAll { $0.id == pipeline.id }
        let url = baseDirectory
            .appendingPathComponent("pipelines")
            .appendingPathComponent("\(pipeline.id.uuidString).json")
        try? fileManager.removeItem(at: url)
    }

    /// All pipelines as a pretty-printed JSON array, for sharing.
    func exportPipelinesData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(pipelines)
    }

    /// Imports pipelines from a JSON export (an array or a single pipeline).
    /// Same-ID pipelines are updated in place — re-importing an edited export
    /// round-trips — and everything else is added. Returns the count handled.
    /// Steps referencing agents that don't exist here still import; they just
    /// run with the default assistant until the agents are imported too.
    @discardableResult
    func importPipelines(from data: Data) -> Int {
        ExportedList<AgentPipeline>(data).map { importPipelines($0.items) } ?? 0
    }

    @discardableResult
    func importPipelines(_ imported: [AgentPipeline]) -> Int {
        for pipeline in imported {
            savePipeline(pipeline)
        }
        return imported.count
    }

    // MARK: - Prompt Snippets

    func savePromptSnippet(_ snippet: PromptSnippet) {
        if let index = promptSnippets.firstIndex(where: { $0.id == snippet.id }) {
            promptSnippets[index] = snippet
        } else {
            promptSnippets.append(snippet)
        }
        let url = baseDirectory
            .appendingPathComponent("prompt_snippets")
            .appendingPathComponent("\(snippet.id.uuidString).json")
        if let data = try? JSONEncoder().encode(snippet) {
            writeOrLog(data, to: url)
        }
    }

    func deletePromptSnippet(_ snippet: PromptSnippet) {
        promptSnippets.removeAll { $0.id == snippet.id }
        let url = baseDirectory
            .appendingPathComponent("prompt_snippets")
            .appendingPathComponent("\(snippet.id.uuidString).json")
        try? fileManager.removeItem(at: url)
    }

    /// Seeds the starter personas exactly once, so the Agents feature isn't an
    /// empty list on first discovery. The one-shot flag (not the list being
    /// empty) is the guard: a user who deletes every agent shouldn't have the
    /// defaults resurrect on next launch. Only called from the production
    /// initializer — tests get a clean, unseeded store.
    private func seedDefaultAgentsIfNeeded() {
        let seedFlag = "didSeedDefaultAgents"
        guard !defaults.bool(forKey: seedFlag), agents.isEmpty else { return }
        for template in Agent.starterTemplates() {
            saveAgent(template)
        }
        defaults.set(true, forKey: seedFlag)
    }

    /// The same for pipelines, once for everyone who has none.
    private func seedDefaultPipelinesIfNeeded() {
        let seedFlag = "didSeedDefaultPipelines"
        guard !defaults.bool(forKey: seedFlag) else { return }
        if pipelines.isEmpty { AgentPipeline.starters(agents: agents).forEach(savePipeline) }
        defaults.set(true, forKey: seedFlag)
    }
}
