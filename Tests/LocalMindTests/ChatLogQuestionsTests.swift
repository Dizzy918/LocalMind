import XCTest
@testable import LocalMind

final class ChatLogQuestionsTests: XCTestCase {
    private let chat = ChatLogText.text("""
    [24.03.26, 18:05:10] Ana: Shall we go to the sea?
    [24.03.26, 18:06:00] Boris Dimov: Yes, on Friday
    [26.03.26, 09:00:00] Ana: I booked the hotel in Varna
    [30.03.26, 09:00:00] Boris Dimov: The car is ready
    """, named: "Family") ?? ""

    /// Asked on Tuesday, 31 March 2026.
    private func ask(_ question: String, after earlier: [String] = []) -> [String] {
        ChatLogQuestions.results(
            for: question, after: earlier, in: [chat], today: Date(timeIntervalSince1970: 1_774_951_200),
            timeZone: TimeZone(identifier: "Europe/Sofia") ?? .gmt, firstWeekday: 2
        )
    }

    func testWhatWasSaidInATime() {
        XCTAssertEqual(ask("What did we talk about last week?"), [
            "3 messages from 2026-03-23 to 2026-03-29 (last week): Tuesday, 24 March 2026 18:05 Ana: Shall we go to the sea? / "
                + "Tuesday, 24 March 2026 18:06 Boris Dimov: Yes, on Friday / Thursday, 26 March 2026 09:00 Ana: I booked the hotel in Varna"
        ])
        XCTAssertEqual(ask("What did Boris say yesterday?").first?.hasSuffix("09:00 Boris Dimov: The car is ready"), true, "\(ask("What did Boris say yesterday?"))")
        XCTAssertEqual(ask("What did Ana write about the hotel last week?").first?.contains("2 messages from Ana from 2026-03-23 to 2026-03-29 (last week), 1 of them with “hotel”: Thursday"), true)
        XCTAssertEqual(ask("What was the last message from Ana?").first?.hasSuffix("09:00 Ana: I booked the hotel in Varna"), true)
        XCTAssertEqual(ask("How many messages did Ana send in March?").first?.hasPrefix("2 messages from Ana"), true)
        XCTAssertEqual(ask("За какво говорихме миналата седмица?").first?.hasPrefix("3 messages"), true)
    }

    func testOtherQuestionsAreLeftAlone() {
        for question in ["What did Ana say about the hotel?", "Write a message to Ana for tomorrow", "What happened in 1948?", "What's the weather like today?"] {
            XCTAssertEqual(ask(question), [], question)
        }
    }

    func testALongTimeFits() throws {
        let raw = (0..<900).map { "[24.03.26, 18:05:10] Ana: Message \($0)" + String(repeating: " word", count: $0 % 30) }.joined(separator: "\n")
        let text = try XCTUnwrap(ChatLogText.text(raw, named: "Family"))
        let found = ChatLogQuestions.results(for: "What did we talk about in March 2026?", in: [text])
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].hasPrefix("900 messages"), found[0])
        XCTAssertTrue(found[0].contains("the longest of them"), found[0])
        XCTAssertLessThan(found[0].count, 5_000)
    }
}
