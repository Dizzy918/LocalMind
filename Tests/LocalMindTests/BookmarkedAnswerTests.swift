import XCTest
@testable import LocalMind

@MainActor
final class BookmarkedAnswerTests: XCTestCase {
    func testBookmarksCarryTheirQuestionNewestFirst() throws {
        var first = ChatMessage(role: .assistant, content: "By boiling it.", timestamp: Date(timeIntervalSince1970: 100))
        first.isBookmarked = true
        var second = ChatMessage(role: .assistant, content: "In June.", timestamp: Date(timeIntervalSince1970: 200))
        second.isBookmarked = true
        let chats = [
            Conversation(title: "Eggs", messages: [ChatMessage(role: .user, content: "How do I cook an egg?"), first]),
            Conversation(title: "Honey", messages: [
                ChatMessage(role: .user, content: "Hello"), ChatMessage(role: .assistant, content: "Hi!"),
                ChatMessage(role: .user, content: "When is honey taken?"), second
            ])
        ]
        let found = BookmarkedAnswer.all(in: chats)
        XCTAssertEqual(found.map(\.question), ["When is honey taken?", "How do I cook an egg?"])
        XCTAssertEqual(found.map(\.chat), ["Honey", "Eggs"])
        XCTAssertTrue(found[0].matches("june HONEY"))
        XCTAssertFalse(found[0].matches("july"))

        // Kept with the chat, and chats from before there were any still open.
        let saved = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(first))
        XCTAssertEqual(saved.isBookmarked, true)
    }
}
