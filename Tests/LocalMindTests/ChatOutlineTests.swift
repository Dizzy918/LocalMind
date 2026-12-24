import XCTest
@testable import LocalMind

final class ChatOutlineTests: XCTestCase {
    func testEachQuestionIsListedWithHowItsAnswerBegins() {
        let messages = [
            ChatMessage(role: .user, content: "Where is Kyoto?"),
            ChatMessage(role: .assistant, content: "<think>Easy.</think>## Kyoto\n\n**Kyoto** is in Japan."),
            ChatMessage(role: .user, content: ComposerAttachment.message(text: "", attachments: [ComposerAttachment(name: "Budget.csv", fullText: "a,b")])),
            ChatMessage(role: .user, content: "And the food?")
        ]
        XCTAssertTrue(ChatOutline.isWorthShowing(for: messages))
        XCTAssertFalse(ChatOutline.isWorthShowing(for: Array(messages.prefix(3))))
        let outline = ChatOutline(messages)
        XCTAssertEqual(outline.entries.map(\.question), ["Where is Kyoto?", "Budget.csv", "And the food?"])
        XCTAssertEqual(outline.entries.map(\.answer), ["Kyoto Kyoto is in Japan.", "", ""])
        XCTAssertEqual(outline.entries.map(\.id), [messages[0].id, messages[2].id, messages[3].id])
        XCTAssertEqual(outline.matching("japan kyoto").map(\.number), [1])
        XCTAssertEqual(outline.matching(" ").count, 3)
    }
}
