import XCTest
@testable import LocalMind

final class ChosenChatsTests: XCTestCase {
    private let ids = (0..<6).map { _ in UUID() }

    func testCommandClickAddsToTheOpenChat() {
        var chosen = ChosenChats()
        chosen.toggle(ids[3], open: ids[1], in: ids)
        XCTAssertEqual(chosen.ids, [ids[1], ids[3]])
        chosen.toggle(ids[1], open: ids[1], in: ids)
        XCTAssertEqual(chosen.ids, [ids[3]])
    }

    func testAnOpenChatThatIsNotListedIsNotChosen() {
        var chosen = ChosenChats()
        chosen.toggle(ids[3], open: UUID(), in: ids)
        XCTAssertEqual(chosen.ids, [ids[3]])
    }

    func testShiftClickTakesEverythingUpToIt() {
        var chosen = ChosenChats()
        chosen.extend(to: ids[3], open: ids[1], in: ids)
        XCTAssertEqual(chosen.ids, Set(ids[1...3]))
        // From where it started, not from the last ⇧-click.
        chosen.extend(to: ids[0], open: ids[1], in: ids)
        XCTAssertEqual(chosen.ids, Set(ids[0...3]))
        chosen.clear()
        chosen.extend(to: ids[5], open: nil, in: ids)
        XCTAssertEqual(chosen.ids, [ids[5]])
    }

    func testADragOfSeveralChatsNamesThemAll() {
        let payload = ids.map(ConversationDrag.payload(for:)).joined(separator: "\n")
        XCTAssertEqual(ConversationDrag.conversationIDs(in: payload), ids)
        XCTAssertEqual(ConversationDrag.conversationIDs(in: "some text"), [])
    }

    @MainActor
    func testSeveralDeletedChatsComeBackTogether() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ChosenChatsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = DataStore(baseDirectoryOverride: folder, defaults: defaults)
        let chats = (1...4).map { Conversation(title: "Chat \($0)", messages: [ChatMessage(role: .user, content: "Hi")]) }
        chats.forEach(store.saveConversation)
        defaults.set("unsent", forKey: DataStore.draftKey(for: chats[2].id))
        var told: [UUID] = []
        store.onConversationsDeleted = { told += $0 }

        store.setPinned(true, for: chats)
        XCTAssertTrue(store.conversations.allSatisfy(\.isPinned))
        store.deleteConversations(Array(chats[1...3]), undoable: true)
        XCTAssertEqual(store.conversations.map(\.title), ["Chat 1"])
        XCTAssertEqual(told, chats[1...3].map(\.id))
        XCTAssertEqual(store.recentlyDeleted?.name, "3 chats")
        XCTAssertNil(defaults.string(forKey: DataStore.draftKey(for: chats[2].id)))

        store.undoDelete()
        XCTAssertEqual(Set(store.conversations.map(\.title)), ["Chat 1", "Chat 2", "Chat 3", "Chat 4"])
        XCTAssertEqual(defaults.string(forKey: DataStore.draftKey(for: chats[2].id)), "unsent")
    }
}
