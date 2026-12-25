//
//  DataStoreTests.swift
//  LocalMindTests
//
//  Tests for DataStore persistence, compression, and search.
//

import XCTest
@testable import LocalMind

final class DataStoreTests: XCTestCase {

    var dataStore: DataStore!
    var testDir: URL!

    override func setUp() {
        super.setUp()
        // Fresh isolated temp directory per test, passed explicitly to
        // DataStore via the test-only initializer. Without this, every
        // test run would leak conversations into the user's real
        // Application Support folder.
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)

        dataStore = DataStore(baseDirectoryOverride: testDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: testDir)
        dataStore = nil
        super.tearDown()
    }

    // MARK: - Merge

    /// Nothing of a temporary chat reaches the disk until it's kept.
    func testATemporaryChatIsOnDiskOnlyOnceKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("temporary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "temporary-\(UUID().uuidString)"))
        let store = DataStore(baseDirectoryOverride: folder, defaults: defaults)
        func reloaded() -> [UUID] {
            DataStore.waitForPendingSaves()
            return DataStore(baseDirectoryOverride: folder, defaults: defaults).conversations.map(\.id)
        }

        var chat = Conversation(title: "Private", messages: [ChatMessage(role: .user, content: "Between us")])
        chat.isTemporary = true
        store.saveConversation(chat)
        store.renameConversation(chat, to: "Still private")
        let copy = store.duplicateConversation(chat)
        XCTAssertTrue(copy.isTemporary)
        XCTAssertEqual(store.conversations.count, 2)
        XCTAssertEqual(reloaded(), [])

        store.keepConversation(chat)
        // An answer that began before it was kept saves its own copy.
        store.saveConversation(chat)
        XCTAssertEqual(reloaded(), [chat.id])

        // Merging deletes the source, so what a saved one said stays saved.
        store.mergeConversation(try XCTUnwrap(store.conversations.first { $0.id == chat.id }), into: copy)
        XCTAssertEqual(reloaded(), [copy.id])
    }

    func testMergeConversationOrdersMessagesByTimestamp() {
        // Source is the OLDER conversation — its messages must interleave
        // before the target's, not get appended after them.
        let earlier = Date(timeIntervalSinceNow: -3600)
        let source = Conversation(
            title: "Old chat",
            messages: [
                ChatMessage(role: .user, content: "first ever", timestamp: earlier),
                ChatMessage(role: .assistant, content: "reply to first", timestamp: earlier.addingTimeInterval(10))
            ]
        )
        let target = Conversation(
            title: "New chat",
            messages: [
                ChatMessage(role: .user, content: "newer message", timestamp: Date())
            ]
        )
        dataStore.saveConversation(source)
        dataStore.saveConversation(target)

        dataStore.mergeConversation(source, into: target)

        let merged = dataStore.conversations.first { $0.id == target.id }!
        XCTAssertEqual(merged.messages.map(\.content), ["first ever", "reply to first", "newer message"])
        XCTAssertFalse(dataStore.conversations.contains { $0.id == source.id })
    }

    func testUndoingAMergeSplitsTheChatsBack() throws {
        let source = Conversation(title: "Source", messages: [ChatMessage(role: .user, content: "from source")])
        let target = Conversation(title: "Target", messages: [ChatMessage(role: .user, content: "from target")])
        dataStore.saveConversation(source)
        dataStore.saveConversation(target)

        let undo = try XCTUnwrap(dataStore.mergeConversation(source, into: target))
        XCTAssertTrue(dataStore.undoMerge(undo))
        XCTAssertEqual(dataStore.conversations.first { $0.id == target.id }?.messages.map(\.content), ["from target"])
        XCTAssertEqual(dataStore.conversations.first { $0.id == source.id }?.messages.map(\.content), ["from source"])
        XCTAssertFalse(dataStore.undoMerge(undo), "already split")
    }

    func testMergingBringsAlongWhatWasntSent() throws {
        let suite = "LocalMindTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DataStore(baseDirectoryOverride: testDir, defaults: defaults)
        let source = Conversation(title: "Source", messages: [ChatMessage(role: .user, content: "a")])
        let target = Conversation(title: "Target", messages: [ChatMessage(role: .user, content: "b")])
        store.saveConversation(source)
        store.saveConversation(target)
        let sourceKey = DataStore.draftKey(for: source.id), targetKey = DataStore.draftKey(for: target.id)
        defaults.set("half a thought", forKey: sourceKey)

        let undo = try XCTUnwrap(store.mergeConversation(source, into: target))
        XCTAssertEqual(defaults.string(forKey: targetKey), "half a thought")
        XCTAssertTrue(store.undoMerge(undo))
        XCTAssertEqual(defaults.string(forKey: sourceKey), "half a thought")
        XCTAssertNil(defaults.string(forKey: targetKey))

        // A draft of the target's own stays.
        defaults.set("mine", forKey: targetKey)
        XCTAssertNotNil(store.mergeConversation(source, into: target))
        XCTAssertEqual(defaults.string(forKey: targetKey), "mine")
    }

    func testAMergeIsntUndoneOnceTheMergedChatHasMoved() throws {
        let source = Conversation(title: "Source", messages: [ChatMessage(role: .user, content: "a")])
        let target = Conversation(title: "Target", messages: [ChatMessage(role: .user, content: "b")])
        dataStore.saveConversation(source)
        dataStore.saveConversation(target)
        let undo = try XCTUnwrap(dataStore.mergeConversation(source, into: target))

        var merged = try XCTUnwrap(dataStore.conversations.first { $0.id == target.id })
        merged.messages.append(ChatMessage(role: .assistant, content: "new answer"))
        dataStore.saveConversation(merged)

        XCTAssertFalse(dataStore.undoMerge(undo), "undoing would lose the new answer")
        XCTAssertEqual(dataStore.conversations.first { $0.id == target.id }?.messages.count, 3)
    }

    func testMergeUsesTheStoredChatNotAStaleCopy() {
        var target = Conversation(title: "Target", messages: [ChatMessage(role: .user, content: "q")])
        let stale = target
        dataStore.saveConversation(target)
        target.messages.append(ChatMessage(role: .assistant, content: "answer that came in"))
        dataStore.saveConversation(target)
        let source = Conversation(title: "Source", messages: [ChatMessage(role: .user, content: "s")])
        dataStore.saveConversation(source)

        dataStore.mergeConversation(source, into: stale)
        XCTAssertTrue(dataStore.conversations.first { $0.id == target.id }?.messages
            .contains { $0.content == "answer that came in" } ?? false)
    }

    // MARK: - Compression round-trip

    func testLargeConversationSurvivesCompressionRoundTrip() {
        // >50KB of message content forces the gzip path on save; reloading
        // exercises decompression (including the growing-buffer logic).
        let bigText = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 3000)
        let conversation = Conversation(
            title: "Huge",
            messages: [
                ChatMessage(role: .user, content: bigText),
                ChatMessage(role: .assistant, content: bigText)
            ]
        )
        dataStore.saveConversation(conversation)

        let reloaded = DataStore(baseDirectoryOverride: testDir)
        let loaded = reloaded.conversations.first { $0.id == conversation.id }
        XCTAssertEqual(loaded?.messages.count, 2)
        XCTAssertEqual(loaded?.messages.first?.content, bigText)
    }

    // MARK: - Save & Load

    func testSaveAndRetrieveConversation() {
        let conversation = Conversation(
            title: "Test Chat",
            messages: [
                ChatMessage(role: .user, content: "Hello"),
                ChatMessage(role: .assistant, content: "Hi there!")
            ]
        )

        dataStore.saveConversation(conversation)

        XCTAssertTrue(dataStore.conversations.contains { $0.id == conversation.id })
        XCTAssertEqual(dataStore.conversations.first { $0.id == conversation.id }?.title, "Test Chat")
    }

    func testSaveUpdatesExistingConversation() {
        var conversation = Conversation(title: "Original")
        conversation.messages.append(ChatMessage(role: .user, content: "Hi"))
        dataStore.saveConversation(conversation)

        conversation.title = "Updated"
        dataStore.saveConversation(conversation)

        let stored = dataStore.conversations.first { $0.id == conversation.id }
        XCTAssertEqual(stored?.title, "Updated")
        XCTAssertEqual(dataStore.conversations.filter { $0.id == conversation.id }.count, 1,
                       "Updating shouldn't create duplicates")
    }

    func testDeleteConversation() {
        let conversation = Conversation(title: "To Delete")
        dataStore.saveConversation(conversation)
        XCTAssertTrue(dataStore.conversations.contains { $0.id == conversation.id })

        dataStore.deleteConversation(conversation)
        XCTAssertFalse(dataStore.conversations.contains { $0.id == conversation.id })
        XCTAssertNil(dataStore.recentlyDeleted, "only the sidebar's delete can be undone")
        XCTAssertNil(dataStore.undoDelete())
    }

    /// A new chat typed in and not sent is offered again, after a restart
    /// too, until it's sent or thrown away. Never a temporary one, nor to
    /// another profile.
    func testANewChatThatWasNotSentIsOfferedAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LocalMindTests-\(UUID().uuidString)"))
        let store = DataStore(baseDirectoryOverride: directory, defaults: defaults)
        func type(_ text: String, in chat: Conversation) {
            defaults.set(text, forKey: DataStore.draftKey(for: chat.id))
            store.noteUnsent(chat)
        }
        let empty = Conversation(), first = Conversation(), second = Conversation()
        var temporary = Conversation()
        temporary.isTemporary = true
        store.noteUnsent(empty)
        type("half a\nthought", in: first)
        type("another", in: second)
        type("secret", in: temporary)
        XCTAssertEqual(store.unsentChatsToOffer.map(\.id), [second.id, first.id])
        XCTAssertEqual(store.unsentPreview(of: first.id), "half a thought")
        let window = UUID()
        store.openChatIDs[window] = [second.id]
        XCTAssertEqual(store.unsentChatsToOffer.map(\.id), [first.id], "not while it's open")
        store.openChatIDs[window] = nil

        let reopened = DataStore(baseDirectoryOverride: directory, defaults: defaults)
        XCTAssertEqual(reopened.unsentChatsToOffer.map(\.id), [second.id, first.id])
        XCTAssertEqual(defaults.string(forKey: DataStore.draftKey(for: first.id)), "half a\nthought")

        defaults.set(UUID().uuidString, forKey: "activeProfileID")
        XCTAssertTrue(reopened.unsentChatsToOffer.isEmpty)
        defaults.removeObject(forKey: "activeProfileID")

        var sent = second
        sent.messages = [ChatMessage(role: .user, content: "another")]
        reopened.saveConversation(sent)
        XCTAssertEqual(reopened.unsentChatsToOffer.map(\.id), [first.id])
        reopened.discardUnsent(first.id)
        XCTAssertTrue(reopened.unsentChats.isEmpty)
        XCTAssertNil(defaults.string(forKey: DataStore.draftKey(for: first.id)))
    }

    /// Its view saves what was typed once more as it goes.
    func testWhatWasTypedInADeletedChatIsNotOfferedAsUnsent() {
        let chat = Conversation(title: "Gone", messages: [ChatMessage(role: .user, content: "Hello")])
        let key = DataStore.draftKey(for: chat.id)
        dataStore.saveConversation(chat)
        dataStore.deleteConversation(chat, undoable: true)

        dataStore.defaults.set("half a thought", forKey: key)
        dataStore.noteUnsent(Conversation(id: chat.id))
        XCTAssertTrue(dataStore.unsentChatsToOffer.isEmpty)
        XCTAssertNil(dataStore.defaults.string(forKey: key))
        XCTAssertEqual(dataStore.undoDelete(), chat.id)
        XCTAssertEqual(dataStore.conversations.map(\.title), ["Gone"])
    }

    // MARK: - Lists that are gone

    /// A chat deleted, being answered or not sent when its project or tool
    /// went still names it. Saved like that, it was in no list at all.
    func testAChatOfADeletedProjectOrToolGoesToChats() {
        let project = Project(name: "House")
        let tool = CustomTool(name: "Cook", icon: "leaf", systemPrompt: "Cook.")
        dataStore.saveProject(project)
        dataStore.saveCustomTool(tool)
        let hello = [ChatMessage(role: .user, content: "Hello")]
        let inProject = Conversation(title: "Roof", messages: hello, projectID: project.id)
        let withTool = Conversation(title: "Soup", messages: hello, customToolID: tool.id)
        let unsent = Conversation(projectID: project.id)
        dataStore.saveConversation(inProject)
        dataStore.saveConversation(withTool)
        dataStore.defaults.set("half a thought", forKey: DataStore.draftKey(for: unsent.id))
        dataStore.noteUnsent(unsent)

        dataStore.deleteConversations([inProject, withTool], undoable: true)
        dataStore.deleteProject(project)
        dataStore.deleteCustomTool(tool)
        dataStore.undoDelete()
        XCTAssertEqual(Set(dataStore.conversationsForSelection(.chat).map(\.title)), ["Roof", "Soup"])

        XCTAssertEqual(dataStore.unsentChatsToOffer.map(\.projectID), [nil])
        // Its window has the copy from before.
        dataStore.noteUnsent(unsent)
        XCTAssertEqual(dataStore.unsentChatsToOffer.map(\.projectID), [nil])

        dataStore.saveCustomTool(tool)
        dataStore.saveConversation(withTool)
        XCTAssertEqual(dataStore.conversationsForSelection(.customTool(tool.id)).map(\.title), ["Soup"], "made again")
    }

    func testAChatLeftInAProjectThatIsGoneIsListedAtLaunch() throws {
        let kept = Project(name: "House"), unreadable = Project(name: "Garden")
        dataStore.saveProject(kept)
        dataStore.saveProject(unreadable)
        let hello = [ChatMessage(role: .user, content: "Hello")]
        dataStore.saveConversation(Conversation(title: "Lost", messages: hello, projectID: UUID()))
        dataStore.saveConversation(Conversation(title: "Roof", messages: hello, projectID: kept.id))
        dataStore.saveConversation(Conversation(title: "Roses", messages: hello, projectID: unreadable.id))
        DataStore.waitForPendingSaves()
        try Data("not json".utf8).write(to: testDir.appendingPathComponent("projects/\(unreadable.id.uuidString).json"))

        let reopened = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reopened.conversationsForSelection(.chat).map(\.title), ["Lost"])
        XCTAssertEqual(reopened.conversationsForSelection(.project(kept.id)).map(\.title), ["Roof"])
        XCTAssertEqual(reopened.conversationsForSelection(.project(unreadable.id)).map(\.title), ["Roses"])
    }

    /// Only so many are kept, and the text of the oldest goes with them.
    func testANewChatWaitsWithADocumentToAskAbout() throws {
        let chat = dataStore.unsentChat(with: [ComposerAttachment(name: "Lease.pdf", fullText: "The rent is 900.")])
        defer { dataStore.discardUnsent(chat.id) }
        XCTAssertTrue(dataStore.unsentChatsToOffer.contains { $0.id == chat.id })
        XCTAssertEqual(dataStore.unsentPreview(of: chat.id), "Lease.pdf")
        XCTAssertFalse(dataStore.conversations.contains { $0.id == chat.id })
    }

    func testOnlyTheLatestUnsentChatsAreKept() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LocalMindTests-\(UUID().uuidString)"))
        let store = DataStore(baseDirectoryOverride: directory, defaults: defaults)
        let chats = (0...DataStore.unsentChatsLimit).map { _ in Conversation() }
        for chat in chats {
            defaults.set("text", forKey: DataStore.draftKey(for: chat.id))
            store.noteUnsent(chat)
        }
        XCTAssertEqual(store.unsentChats.map(\.id), chats.dropFirst().map(\.id))
        XCTAssertNil(defaults.string(forKey: DataStore.draftKey(for: chats[0].id)))
    }

    func testUndoBringsBackADeletedChatWithItsDraft() {
        let suite = "LocalMindTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DataStore(baseDirectoryOverride: testDir, defaults: defaults)

        var conversation = Conversation(title: "Keep Me")
        conversation.messages.append(ChatMessage(role: .user, content: "Hello"))
        store.saveConversation(conversation)
        defaults.set("half a thought", forKey: DataStore.draftKey(for: conversation.id))
        defaults.set(Data([1, 2, 3]), forKey: DataStore.draftImageKey(for: conversation.id))

        store.deleteConversation(conversation, undoable: true)
        XCTAssertFalse(store.conversations.contains { $0.id == conversation.id })
        XCTAssertNil(defaults.string(forKey: DataStore.draftKey(for: conversation.id)))
        XCTAssertNil(defaults.data(forKey: DataStore.draftImageKey(for: conversation.id)))
        XCTAssertEqual(store.recentlyDeleted?.id, conversation.id)

        XCTAssertEqual(store.undoDelete(), conversation.id)
        XCTAssertNil(store.recentlyDeleted)
        XCTAssertEqual(store.conversations.first { $0.id == conversation.id }?.messages.first?.content, "Hello")
        XCTAssertEqual(defaults.string(forKey: DataStore.draftKey(for: conversation.id)), "half a thought")
        XCTAssertEqual(defaults.data(forKey: DataStore.draftImageKey(for: conversation.id)), Data([1, 2, 3]))

        // What was left in a new chat that was never sent goes at launch.
        let neverSent = UUID()
        defaults.set("private", forKey: DataStore.draftKey(for: neverSent))
        defaults.set(Data([4]), forKey: DataStore.draftAttachmentsKey(for: neverSent))

        // Saved to disk again, so it survives a relaunch.
        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: defaults)
        XCTAssertTrue(reloaded.conversations.contains { $0.id == conversation.id })
        XCTAssertEqual(defaults.string(forKey: DataStore.draftKey(for: conversation.id)), "half a thought")
        XCTAssertNil(defaults.object(forKey: DataStore.draftKey(for: neverSent)))
        XCTAssertNil(defaults.object(forKey: DataStore.draftAttachmentsKey(for: neverSent)))
    }

    func testAChatBelongsToTheProfileItWasMadeIn() {
        let suite = "LocalMindTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DataStore(baseDirectoryOverride: testDir, defaults: defaults)
        let first = UUID()
        defaults.set(first.uuidString, forKey: "activeProfileID")
        let mine = Conversation(title: "Mine")
        store.saveConversation(mine)
        XCTAssertTrue(store.belongsToActiveProfile(mine.id))

        defaults.set(UUID().uuidString, forKey: "activeProfileID")
        XCTAssertFalse(store.belongsToActiveProfile(mine.id), "another profile's chat")
        XCTAssertFalse(store.belongsToActiveProfile(UUID()), "no such chat")
    }

    func testDeletingAProfilesChatsLeavesOtherProfilesAlone() {
        let gone = UUID(), kept = UUID()
        var first = Conversation(title: "First", messages: [ChatMessage(role: .user, content: "hi")])
        first.profileID = gone
        var archived = Conversation(title: "Archived", messages: [ChatMessage(role: .user, content: "old")])
        archived.profileID = gone
        archived.isArchived = true
        var other = Conversation(title: "Other", messages: [ChatMessage(role: .user, content: "mine")])
        other.profileID = kept
        var trashed = Conversation(title: "Trashed", messages: [ChatMessage(role: .user, content: "bin")])
        trashed.profileID = gone
        [first, archived, other, trashed].forEach(dataStore.saveConversation)
        dataStore.deleteConversation(trashed, undoable: true)

        XCTAssertEqual(dataStore.conversationCount(ownedBy: gone), 2)
        XCTAssertEqual(dataStore.deleteConversations(ownedBy: gone), 2)
        XCTAssertEqual(dataStore.conversations.map(\.id), [other.id])
        XCTAssertNil(dataStore.undoDelete(), "nothing of the deleted profile comes back")

        let reloaded = DataStore(baseDirectoryOverride: testDir)
        XCTAssertEqual(reloaded.conversations.map(\.id), [other.id], "the files went too")
    }

    func testProfileDeletionSaysWhatGoes() {
        XCTAssertEqual(SignInView.deletionMessage(chatCount: 0), "It has no chats. Its projects, automations and focus sessions go with it. This can\u{2019}t be undone.")
        XCTAssertEqual(SignInView.deletionMessage(chatCount: 1), "Its 1 chat will be deleted too. Its projects, automations and focus sessions go with it. This can\u{2019}t be undone.")
        XCTAssertEqual(SignInView.deletionMessage(chatCount: 12), "Its 12 chats will be deleted too. Its projects, automations and focus sessions go with it. This can\u{2019}t be undone.")
    }

    func testLaunchReadsEveryChatPlainOrCompressedAndSkipsBrokenFiles() throws {
        var saved: [UUID] = []
        for index in 0..<40 {
            // Every fourth one is big enough to be stored compressed.
            let text = index % 4 == 0 ? String(repeating: "long answer ", count: 6_000) : "short \(index)"
            let convo = Conversation(title: "Chat \(index)", messages: [ChatMessage(role: .user, content: text)])
            dataStore.saveConversation(convo)
            saved.append(convo.id)
        }
        DataStore.waitForPendingSaves()
        let folder = testDir.appendingPathComponent("conversations")
        try Data("not json".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains { $0.hasSuffix(".json.gz") }, "some were compressed")

        let loaded = DataStore.loadConversations(in: folder)
        XCTAssertEqual(Set(loaded.map(\.id)), Set(saved))
        XCTAssertEqual(loaded.first { $0.id == saved[0] }?.messages.first?.content.count, 72_000)
    }

    /// A long chat is saved under another name than a short one, and the old
    /// file goes only once the new one is there. Force-quit in between, both
    /// were left: the chat was listed twice, and the old one could win.
    func testAChatLeftInTwoFilesIsLoadedOnceAsLastSaved() throws {
        let folder = testDir.appendingPathComponent("conversations")
        var chat = Conversation(title: "Old", messages: [ChatMessage(role: .user, content: "Hello")])
        let long = ChatMessage(role: .assistant, content: String(repeating: "long answer ", count: 6_000))
        let plain = folder.appendingPathComponent("\(chat.id.uuidString).json")
        let old = try JSONEncoder().encode(chat)
        chat.title = "New"
        chat.messages.append(long)
        dataStore.saveConversation(chat)
        DataStore.waitForPendingSaves()

        for (age, title) in [(-60.0, "New"), (60.0, "Old")] {
            try old.write(to: plain)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(age)], ofItemAtPath: plain.path)
            XCTAssertEqual(DataStore.loadConversations(in: folder).map(\.title), [title])
        }
    }

    /// Names and answers have curly ones, and the keyboard types straight ones.
    func testAnApostropheIsFoundHoweverItIsWritten() throws {
        let curly = Conversation(title: "Hamlet", messages: [ChatMessage(role: .assistant, content: "It’s Shakespeare’s longest play")])
        let straight = Conversation(title: "l'été", messages: [ChatMessage(role: .user, content: "Hello")])
        dataStore.saveConversation(curly)
        dataStore.saveConversation(straight)
        XCTAssertEqual(dataStore.searchConversations(query: "shakespeare's").map(\.title), ["Hamlet"])
        XCTAssertEqual(dataStore.searchConversations(query: "l’été").map(\.title), ["l'été"])
        let snippet = try XCTUnwrap(dataStore.searchSnippet(for: curly, query: "shakespeare's"))
        let range = try XCTUnwrap(SearchSnippetView.highlight(in: snippet, term: "shakespeare's"))
        XCTAssertEqual(String(Array(snippet)[range]), "Shakespeare’s")
    }

    func testSearchingAManyChatsFindsTheSameAsOneByOne() {
        let chats = (0..<300).map { index in
            Conversation(title: "Chat \(index)", messages: [
                ChatMessage(role: .user, content: index % 7 == 0 ? "about Lisbon trams" : "nothing here \(index)")
            ])
        }
        let found = DataStore.matching(chats, terms: ["lisbon", "TRAMS"])
        XCTAssertEqual(found.map(\.id), chats.filter { $0.messages[0].content.contains("Lisbon") }.map(\.id),
                       "the same chats, in the same order")
        XCTAssertEqual(found.count, 43)
    }

    func testUndoIsOfferedOnlyForAMomentAndToTheChatsOwner() throws {
        let suite = "LocalMindUndoOffer-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = UUID()
        defaults.set(owner.uuidString, forKey: "activeProfileID")
        let store = DataStore(baseDirectoryOverride: testDir, defaults: defaults)
        let chat = Conversation(title: "Private", messages: [ChatMessage(role: .user, content: "Hello")])
        store.saveConversation(chat)
        store.deleteConversation(chat, undoable: true)

        let deleted = try XCTUnwrap(store.recentlyDeleted)
        XCTAssertEqual(store.recentlyDeletedToOffer(at: deleted.deletedAt.addingTimeInterval(5))?.id, chat.id)
        XCTAssertNil(store.recentlyDeletedToOffer(at: deleted.deletedAt.addingTimeInterval(DataStore.undoOfferPeriod)))

        // Someone else signs in: not theirs to see.
        defaults.set(UUID().uuidString, forKey: "activeProfileID")
        XCTAssertNil(store.recentlyDeletedToOffer(at: deleted.deletedAt))
        defaults.set(owner.uuidString, forKey: "activeProfileID")
        XCTAssertEqual(store.undoDelete(), chat.id, "Edit \u{2192} Undo still has it")
    }

    func testUndoIsLetGoByForgettingAndByDeletingEverything() {
        let first = Conversation(title: "First")
        dataStore.saveConversation(first)
        dataStore.deleteConversation(first, undoable: true)
        dataStore.forgetRecentlyDeleted()
        XCTAssertNil(dataStore.undoDelete())

        let second = Conversation(title: "Second")
        dataStore.saveConversation(second)
        dataStore.deleteConversation(second, undoable: true)
        dataStore.deleteAllConversations()
        XCTAssertNil(dataStore.undoDelete(), "Delete All can't be undone one chat at a time")
        XCTAssertTrue(dataStore.conversations.isEmpty)
    }

    // MARK: - Search

    func testSearchMatchesTitleWord() {
        var conversation = Conversation(title: "Python Tutorial")
        conversation.messages.append(ChatMessage(role: .user, content: "Hello"))
        dataStore.saveConversation(conversation)

        let results = dataStore.searchConversations(query: "python")
        XCTAssertTrue(results.contains { $0.id == conversation.id })
    }

    func testSearchMatchesMessageContent() {
        var conversation = Conversation(title: "General Chat")
        conversation.messages.append(ChatMessage(role: .user, content: "Tell me about turtles"))
        conversation.messages.append(ChatMessage(role: .assistant, content: "Turtles are reptiles"))
        dataStore.saveConversation(conversation)

        let results = dataStore.searchConversations(query: "turtle")
        XCTAssertTrue(results.contains { $0.id == conversation.id },
                      "Search should find content in messages, not just titles")
    }

    func testSearchMultiWordRequiresAllTerms() {
        var conversation = Conversation(title: "Python Help")
        conversation.messages.append(ChatMessage(role: .user, content: "How do I sort a list?"))
        dataStore.saveConversation(conversation)

        let bothMatch = dataStore.searchConversations(query: "python sort")
        let oneMissing = dataStore.searchConversations(query: "python javascript")

        XCTAssertTrue(bothMatch.contains { $0.id == conversation.id })
        XCTAssertFalse(oneMissing.contains { $0.id == conversation.id })
    }

    func testSearchIsCaseInsensitive() {
        var conversation = Conversation(title: "Coffee Shop")
        conversation.messages.append(ChatMessage(role: .user, content: "Hi"))
        dataStore.saveConversation(conversation)

        XCTAssertTrue(dataStore.searchConversations(query: "COFFEE").contains { $0.id == conversation.id })
        XCTAssertTrue(dataStore.searchConversations(query: "coffee").contains { $0.id == conversation.id })
        XCTAssertTrue(dataStore.searchConversations(query: "CoFfEe").contains { $0.id == conversation.id })
    }

    func testSearchEmptyQueryReturnsEmpty() {
        var conversation = Conversation(title: "Anything")
        conversation.messages.append(ChatMessage(role: .user, content: "Anything"))
        dataStore.saveConversation(conversation)

        XCTAssertEqual(dataStore.searchConversations(query: "").count, 0)
        XCTAssertEqual(dataStore.searchConversations(query: "   ").count, 0)
    }

    // MARK: - Tags

    private func savedConversation(_ title: String, text: String = "hello") -> Conversation {
        var convo = Conversation(title: title)
        convo.messages.append(ChatMessage(role: .user, content: text))
        dataStore.saveConversation(convo)
        return dataStore.conversations.first { $0.id == convo.id }!
    }

    func testTagsAreNormalisedOnWrite() {
        let convo = savedConversation("Tagged")
        dataStore.setTags(["  Work ", "WORK", "urgent", ""], for: convo)

        let stored = dataStore.conversations.first { $0.id == convo.id }
        // Case and whitespace variants are one tag, not three that look alike.
        XCTAssertEqual(stored?.tags, ["work", "urgent"])
    }

    func testAddAndRemoveTag() {
        var convo = savedConversation("Tagged")
        dataStore.addTag("Research", to: convo)
        convo = dataStore.conversations.first { $0.id == convo.id }!
        XCTAssertEqual(convo.tags, ["research"])

        dataStore.removeTag("RESEARCH", from: convo)
        XCTAssertEqual(dataStore.conversations.first { $0.id == convo.id }?.tags, [])
    }

    func testFilteringBySelectionAndTag() {
        let tagged = savedConversation("Has tag")
        _ = savedConversation("No tag")
        dataStore.addTag("work", to: tagged)

        let all = dataStore.conversationsForSelection(.chat)
        let filtered = dataStore.conversationsForSelection(.chat, tag: "work")
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(filtered.map(\.id), [tagged.id])
    }

    func testDeletingATagRemovesItEverywhere() {
        let first = savedConversation("One")
        let second = savedConversation("Two")
        dataStore.addTag("temp", to: first)
        dataStore.addTag("temp", to: second)
        XCTAssertEqual(dataStore.allTags, ["temp"])

        dataStore.deleteTagEverywhere("temp")
        XCTAssertTrue(dataStore.allTags.isEmpty)
        XCTAssertTrue(dataStore.conversations.allSatisfy { $0.tags.isEmpty })
    }

    func testDeletingATagLeavesOtherProfilesTagsAlone() {
        let me = UUID(), other = UUID()
        var mine = Conversation(title: "Mine", messages: [ChatMessage(role: .user, content: "a")])
        mine.profileID = me
        mine.tags = ["work"]
        var theirs = Conversation(title: "Theirs", messages: [ChatMessage(role: .user, content: "b")])
        theirs.profileID = other
        theirs.tags = ["work"]
        dataStore.saveConversation(mine)
        dataStore.saveConversation(theirs)
        dataStore.defaults.set(me.uuidString, forKey: "activeProfileID")

        XCTAssertEqual(dataStore.conversationCount(taggedWith: "Work"), 1)
        dataStore.deleteTagEverywhere("work")
        XCTAssertEqual(dataStore.conversations.first { $0.id == mine.id }?.tags, [])
        XCTAssertEqual(dataStore.conversations.first { $0.id == theirs.id }?.tags, ["work"])
    }

    func testSidebarActionsOnAnOldCopyKeepNewerMessages() {
        // The sidebar row was drawn before the answer finished streaming.
        let rowCopy = savedConversation("Streaming")
        var fresh = rowCopy
        fresh.messages.append(ChatMessage(role: .assistant, content: "the answer"))
        dataStore.saveConversation(fresh)

        dataStore.togglePin(rowCopy)
        dataStore.toggleArchive(rowCopy)
        dataStore.addTag("kept", to: rowCopy)
        dataStore.moveConversation(rowCopy, toProject: UUID())

        let stored = dataStore.conversations.first { $0.id == rowCopy.id }!
        XCTAssertEqual(stored.messages.map(\.content), ["hello", "the answer"])
        XCTAssertTrue(stored.isArchived)
        XCTAssertFalse(stored.isPinned, "archiving unpins")
        XCTAssertEqual(stored.tags, ["kept"])
        XCTAssertNotNil(stored.projectID)
    }

    func testRenamingKeepsTheNameOnOneLineAndIgnoresBlanks() {
        let rowCopy = savedConversation("Old name")
        var fresh = rowCopy
        fresh.messages.append(ChatMessage(role: .assistant, content: "the answer"))
        dataStore.saveConversation(fresh)

        dataStore.renameConversation(rowCopy, to: "  Tax\nquestions ")
        var stored = dataStore.conversations.first { $0.id == rowCopy.id }!
        XCTAssertEqual(stored.title, "Tax questions")
        XCTAssertEqual(stored.messages.count, 2, "renaming an old copy keeps newer messages")

        dataStore.renameConversation(rowCopy, to: " \n ")
        stored = dataStore.conversations.first { $0.id == rowCopy.id }!
        XCTAssertEqual(stored.title, "Tax questions")
    }

    func testDuplicatingAChatKeepsItsSettingsAndCanStopPartWay() {
        var convo = Conversation(title: "Trip", agentID: UUID(), projectID: UUID())
        let answer = ChatMessage(role: .assistant, content: "Lisbon")
        convo.messages = [
            ChatMessage(role: .user, content: "Where to?"), answer,
            ChatMessage(role: .user, content: "When?"), ChatMessage(role: .assistant, content: "May")
        ]
        convo.isPinned = true
        convo.tags = ["travel"]
        convo.contextSummary = "Planning a trip"
        convo.summarizedMessageCount = 3
        dataStore.saveConversation(convo)

        let whole = dataStore.duplicateConversation(convo)
        XCTAssertNotEqual(whole.id, convo.id)
        XCTAssertEqual(whole.title, "Trip copy")
        XCTAssertEqual(Conversation.copyTitle(for: "Trip copy"), "Trip copy 2")
        XCTAssertEqual(Conversation.copyTitle(for: "Trip copy 9"), "Trip copy 10")
        XCTAssertEqual(Conversation.copyTitle(for: "Photocopy"), "Photocopy copy")
        XCTAssertEqual(whole.messages.map(\.content), ["Where to?", "Lisbon", "When?", "May"])
        XCTAssertEqual(whole.agentID, convo.agentID)
        XCTAssertEqual(whole.tags, ["travel"])
        XCTAssertFalse(whole.isPinned)
        XCTAssertEqual(whole.contextSummary, "Planning a trip")
        XCTAssertEqual(SidebarSelection(for: whole), .project(convo.projectID!), "a copy of a project chat stays in the project")
        XCTAssertEqual(SidebarSelection(for: Conversation()), .chat)

        let part = dataStore.duplicateConversation(convo, through: answer.id)
        XCTAssertEqual(part.messages.map(\.content), ["Where to?", "Lisbon"])
        XCTAssertNil(part.contextSummary, "the summary stands in for messages the copy doesn't have")
        XCTAssertEqual(part.summarizedMessageCount, 0)
        XCTAssertEqual(dataStore.conversations.filter { $0.title == "Trip copy" }.count, 2)
        XCTAssertEqual(dataStore.conversations.first { $0.id == convo.id }?.messages.count, 4, "the original is untouched")
    }

    func testArchivedChatsAreListedApartFromTheRest() {
        let kept = savedConversation("Kept")
        let archived = savedConversation("Old")
        dataStore.toggleArchive(archived)
        XCTAssertEqual(dataStore.conversationsForSelection(.chat).map(\.title), ["Kept"])
        XCTAssertEqual(dataStore.archivedConversations(for: .chat).map(\.title), ["Old"])
        dataStore.toggleArchive(archived)
        XCTAssertEqual(Set(dataStore.conversationsForSelection(.chat).map(\.id)), [kept.id, archived.id])
        XCTAssertTrue(dataStore.archivedConversations(for: .chat).isEmpty)
    }

    func testOnlyAStandInTitleIsReplacedByAGeneratedOne() {
        XCTAssertTrue(Conversation.isStandInTitle("New Conversation", firstMessage: "How do I sort?"))
        XCTAssertTrue(Conversation.isStandInTitle("How do I sort?", firstMessage: "How do I sort?"))
        XCTAssertFalse(Conversation.isStandInTitle("Sorting homework", firstMessage: "How do I sort?"))
        XCTAssertEqual(Conversation.chosenName(" Trip\r\nplans "), "Trip plans")
        XCTAssertNil(Conversation.chosenName(" \n\t"))
    }

    func testTagsSurviveAReload() {
        let convo = savedConversation("Persisted")
        dataStore.setTags(["keepme"], for: convo)

        let reloaded = DataStore(baseDirectoryOverride: testDir, defaults: dataStore.defaults)
        XCTAssertEqual(reloaded.conversations.first { $0.id == convo.id }?.tags, ["keepme"])
    }

    func testLegacyConversationWithoutTagsDecodes() throws {
        // Files written before tags existed must still load.
        let json = """
        {"id":"\(UUID().uuidString)","title":"Old","messages":[],"toolType":"chat",
         "createdAt":0,"updatedAt":0}
        """
        let convo = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        XCTAssertTrue(convo.tags.isEmpty)
    }

    // MARK: - Search

    func testSearchMatchesCaseInsensitiveSubstrings() {
        var convo = Conversation(title: "Swift notes")
        convo.messages.append(ChatMessage(role: .user, content: "Investigating CONCURRENCY today"))
        dataStore.saveConversation(convo)

        // Substring, not whole-word, and case-insensitive — the behaviour the
        // removed lowercased index used to provide.
        XCTAssertFalse(dataStore.searchConversations(query: "concur").isEmpty)
        XCTAssertFalse(dataStore.searchConversations(query: "SWIFT").isEmpty)
        XCTAssertTrue(dataStore.searchConversations(query: "kotlin").isEmpty)
    }

    func testSearchFindsAccentedWordsTypedWithoutAccents() {
        var convo = Conversation(title: "Trip notes")
        convo.messages.append(ChatMessage(role: .user, content: "lunch at the café"))
        dataStore.saveConversation(convo)

        XCTAssertFalse(dataStore.searchConversations(query: "CAFÉ").isEmpty, "case is folded")
        XCTAssertFalse(dataStore.searchConversations(query: "Cafe").isEmpty)
        XCTAssertTrue(dataStore.searchConversations(query: "cafes").isEmpty)
        XCTAssertTrue(dataStore.searchConversations(query: "càfe").isEmpty, "an accent that's typed is meant")
        XCTAssertEqual(dataStore.searchSnippet(for: convo, query: "cafe"), "lunch at the café")
        XCTAssertEqual(SearchSnippetView.highlight(in: "lunch at the café", term: "cafe"), 13..<17)
    }

    func testSearchRequiresEveryTerm() {
        var convo = Conversation(title: "Trip")
        convo.messages.append(ChatMessage(role: .user, content: "flights to Lisbon"))
        dataStore.saveConversation(convo)

        XCTAssertFalse(dataStore.searchConversations(query: "flights Lisbon").isEmpty)
        XCTAssertTrue(dataStore.searchConversations(query: "flights Berlin").isEmpty)
    }

    func testSearchFindsEditedContentImmediately() {
        // The old index was updated on save; searching live means an edit can
        // never leave a stale entry behind.
        var convo = Conversation(title: "Draft")
        convo.messages.append(ChatMessage(role: .user, content: "original wording"))
        dataStore.saveConversation(convo)

        convo = dataStore.conversations.first { $0.id == convo.id }!
        convo.messages[0].content = "replacement wording"
        dataStore.saveConversation(convo)

        XCTAssertTrue(dataStore.searchConversations(query: "original").isEmpty)
        XCTAssertFalse(dataStore.searchConversations(query: "replacement").isEmpty)
    }

    func testSearchIsScopedToActiveProfile() {
        // saveConversation stamps the active profile (read from the store's
        // injected defaults) onto new conversations, and search must only
        // return the active profile's matches. The store uses its own isolated
        // suite, so writing the key here can't be polluted by — or pollute —
        // another parallel test process.
        let key = "activeProfileID"
        let defaults = dataStore.defaults

        let profileA = UUID()
        let profileB = UUID()

        defaults.set(profileA.uuidString, forKey: key)
        var convoA = Conversation(title: "A chat")
        convoA.messages.append(ChatMessage(role: .user, content: "alpha secret"))
        dataStore.saveConversation(convoA)

        defaults.set(profileB.uuidString, forKey: key)
        var convoB = Conversation(title: "B chat")
        convoB.messages.append(ChatMessage(role: .user, content: "beta secret"))
        dataStore.saveConversation(convoB)

        // Active profile is B: searching for A's word must return nothing.
        XCTAssertTrue(dataStore.searchConversations(query: "alpha").isEmpty,
                      "Profile B must not see profile A's conversations in search")
        XCTAssertTrue(dataStore.searchConversations(query: "beta").contains { $0.id == convoB.id })

        // Switch to A: now A's word matches and B's does not.
        defaults.set(profileA.uuidString, forKey: key)
        XCTAssertTrue(dataStore.searchConversations(query: "alpha").contains { $0.id == convoA.id })
        XCTAssertTrue(dataStore.searchConversations(query: "beta").isEmpty,
                      "Profile A must not see profile B's conversations in search")
    }

    func testSearchAfterDeleteDoesNotMatch() {
        var conversation = Conversation(title: "Lemon Cake Recipe")
        conversation.messages.append(ChatMessage(role: .user, content: "Hi"))
        dataStore.saveConversation(conversation)

        XCTAssertTrue(dataStore.searchConversations(query: "lemon").contains { $0.id == conversation.id })

        dataStore.deleteConversation(conversation)
        XCTAssertFalse(dataStore.searchConversations(query: "lemon").contains { $0.id == conversation.id })
    }

    // MARK: - Sorting

    func testConversationsForSelectionExcludesEmptyMessages() {
        let emptyConversation = Conversation(title: "Empty")
        var fullConversation = Conversation(title: "Full")
        fullConversation.messages.append(ChatMessage(role: .user, content: "Hi"))

        dataStore.saveConversation(emptyConversation)
        dataStore.saveConversation(fullConversation)

        let visible = dataStore.conversationsForSelection(.chat)
        XCTAssertTrue(visible.contains { $0.id == fullConversation.id })
        XCTAssertFalse(visible.contains { $0.id == emptyConversation.id },
                       "Empty conversations shouldn't appear in the sidebar")
    }

    func testConversationsSortedByUpdatedAt() {
        var older = Conversation(title: "Older")
        older.messages.append(ChatMessage(role: .user, content: "Hi"))
        older.updatedAt = Date(timeIntervalSinceNow: -3600)

        var newer = Conversation(title: "Newer")
        newer.messages.append(ChatMessage(role: .user, content: "Hi"))
        newer.updatedAt = Date()

        dataStore.saveConversation(older)
        dataStore.saveConversation(newer)

        let visible = dataStore.conversationsForSelection(.chat)
        let olderIndex = visible.firstIndex { $0.id == older.id }
        let newerIndex = visible.firstIndex { $0.id == newer.id }

        XCTAssertNotNil(olderIndex)
        XCTAssertNotNil(newerIndex)
        XCTAssertLessThan(newerIndex!, olderIndex!, "Newer conversations should sort first")
    }

    func testDiskUsageCountsEveryFileInTheFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = folder.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(DataStore.diskUsage(of: folder), 0)
        try Data(repeating: 1, count: 10_000).write(to: folder.appendingPathComponent("a.json"))
        try Data(repeating: 2, count: 20_000).write(to: nested.appendingPathComponent("b.json"))
        XCTAssertGreaterThanOrEqual(DataStore.diskUsage(of: folder), 30_000, "files in subfolders count too")
        XCTAssertEqual(DataStore.diskUsage(of: folder.appendingPathComponent("missing")), 0)
    }

    func testAChatIsFoundByItsIDAsChatsComeAndGo() {
        func chat(_ title: String, tags: [String] = []) -> Conversation {
            var chat = Conversation(title: title)
            chat.messages.append(ChatMessage(role: .user, content: title))
            chat.tags = tags
            return chat
        }
        let first = chat("First", tags: ["work"]), second = chat("Second"), third = chat("Third", tags: ["home"])
        XCTAssertNil(dataStore.conversation(withID: first.id))
        for one in [first, second, third] { dataStore.saveConversation(one) }
        for one in [first, second, third] { XCTAssertEqual(dataStore.conversation(withID: one.id)?.title, one.title) }
        XCTAssertEqual(dataStore.allTags, ["home", "work"])

        dataStore.deleteConversation(first)
        XCTAssertNil(dataStore.conversation(withID: first.id))
        XCTAssertFalse(dataStore.hasConversation(first.id))
        XCTAssertEqual(dataStore.conversation(withID: second.id)?.title, "Second")
        XCTAssertEqual(dataStore.conversation(withID: third.id)?.title, "Third")
        XCTAssertEqual(dataStore.allTags, ["home"])

        dataStore.renameConversation(third, to: "Renamed")
        XCTAssertEqual(dataStore.conversation(withID: third.id)?.title, "Renamed")
        XCTAssertEqual(dataStore.conversations.count, 2)
        XCTAssertNil(dataStore.conversation(withID: nil))
    }
}
