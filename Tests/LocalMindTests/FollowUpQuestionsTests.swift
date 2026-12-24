import XCTest
@testable import LocalMind

final class FollowUpQuestionsTests: XCTestCase {
    func testThreePlainLines() {
        XCTAssertEqual(
            FollowUpQuestions.read("How long does it take?\nWhat does it cost?\nCan I do it in winter?"),
            ["How long does it take?", "What does it cost?", "Can I do it in winter?"]
        )
    }

    func testNumbersBulletsQuotesAndPreamble() {
        let reply = """
        <think>What would they ask?</think>
        Here are three questions:

        1. "How long does it take?"
        2) **What does it cost?**
        - Can I do it in 2 days?
        * And with children?
        """
        XCTAssertEqual(FollowUpQuestions.read(reply), ["How long does it take?", "What does it cost?", "Can I do it in 2 days?"])
    }

    func testWhatIsNoQuestionIsLeftOut() {
        XCTAssertEqual(FollowUpQuestions.read("Hello from the test model."), [])
        XCTAssertEqual(FollowUpQuestions.read("Why?\nIt takes three hours.\n?"), ["Why?"])
        XCTAssertEqual(FollowUpQuestions.read(String(repeating: "long ", count: 40) + "?"), [])
    }

    func testTheSameQuestionIsNotOfferedAgain() {
        XCTAssertEqual(
            FollowUpQuestions.read("what is a hive?\nWhy do bees swarm?\nWhy do bees swarm?", after: "What is a hive?"), ["Why do bees swarm?"]
        )
    }

    func testOtherLanguages() {
        XCTAssertEqual(FollowUpQuestions.read("Колко струва?\n費用はいくらですか？"), ["Колко струва?", "費用はいくらですか？"])
    }

    func testOnlyAFullAnswerIsGoneOnFrom() {
        let long = String(repeating: "Bees come back to the same spot. ", count: 8)
        XCTAssertTrue(FollowUpQuestions.suit(ChatMessage(role: .assistant, content: long)))
        XCTAssertFalse(FollowUpQuestions.suit(ChatMessage(role: .user, content: long)))
        XCTAssertFalse(FollowUpQuestions.suit(ChatMessage(role: .assistant, content: "Hello!")))
        XCTAssertFalse(FollowUpQuestions.suit(ChatMessage(role: .assistant, content: long + "Shall I go on?")))
        XCTAssertFalse(FollowUpQuestions.suit(ChatMessage(role: .assistant, content: long + ChatMessage.stoppedMarker)))
        XCTAssertFalse(FollowUpQuestions.suit(ChatMessage(role: .assistant, content: "⚠️ " + long)))
    }
}
