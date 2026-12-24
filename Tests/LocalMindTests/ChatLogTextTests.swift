import XCTest
@testable import LocalMind

final class ChatLogTextTests: XCTestCase {
    private let expected = """
    ## Chat: Family
    3 messages from Tuesday, 3 March 2026 to Wednesday, 4 March 2026. By sender: Ana 2, Boris Dimov 1

    ── Tuesday, 3 March 2026 ──
    18:05 Ana: Shall we go
    to the sea?
    18:06 Boris Dimov: Yes: on Friday

    ── Wednesday, 4 March 2026 ──
    00:10 Ana: Good
    """

    func testWhatsAppAsEachCountryWritesIt() {
        for raw in [
            "[03.03.26, 18:05:10] Ana: Shall we go\nto the sea?\n[03.03.26, 18:06:00] Boris Dimov: Yes: on Friday\n[04.03.26, 00:10:00] Ana: Good",
            "\u{200E}[2026-03-03, 18:05:10] Ana: Shall we go\nto the sea?\n[2026-03-03, 18:06:00] Boris Dimov: Yes: on Friday\n[2026-03-03, 18:07:00] Ana: \u{200E}image omitted\n[2026-03-04, 00:10:00] Ana: Good",
            "3/3/26, 6:04 PM - Messages and calls are end-to-end encrypted.\n3/3/26, 6:05\u{202F}PM - Ana: Shall we go\nto the sea?\n3/3/26, 6:06 PM - Boris Dimov: Yes: on Friday\n3/4/26, 12:10 AM - Ana: Good\n3/4/26, 12:11 AM - Ana: <Media omitted>",
            "03/03/2026 à 18:05 - Ana: Shall we go\r\nto the sea?\r\n03/03/2026 à 18:06 - Boris Dimov: Yes: on Friday\r\n04/03/2026 à 00:10 - Ana: Good\r\n",
            "03/03/2026 18:05 - Ana: Shall we go\nto the sea?\n03/03/2026 18:06 - Boris Dimov: Yes: on Friday\n04/03/2026 00:10 - Ana: Good",
            "3.03.2026 г., 18:05 ч. - Ana: Shall we go\nto the sea?\n3.03.2026 г., 18:06 ч. - Boris Dimov: Yes: on Friday\n4.03.2026 г., 0:10 ч. - Ana: Good"
        ] {
            XCTAssertEqual(ChatLogText.text(raw, named: "Family"), expected, raw)
        }
    }

    func testTelegram() {
        let raw = """
        {"name": "Family", "type": "personal_chat", "id": 1, "messages": [
        {"id": 1, "type": "service", "date": "2026-03-03T18:00:00", "actor": "Ana", "action": "create_group", "text": ""},
        {"id": 2, "type": "message", "date": "2026-03-03T18:05:10", "from": "Ana", "text": "Shall we go\\nto the sea?"},
        {"id": 3, "type": "message", "date": "2026-03-03T18:06:00", "from": "Boris Dimov", "text": ["Yes: ", {"type": "bold", "text": "on Friday"}]},
        {"id": 4, "type": "message", "date": "2026-03-04T00:10:00", "from": "Ana", "text": "Good"}]}
        """
        XCTAssertEqual(ChatLogText.text(raw, named: "result"), expected)
        let all = "{\"chats\": {\"list\": [\(raw), \(raw.replacingOccurrences(of: "Family", with: "Work"))]}}"
        XCTAssertEqual(ChatLogText.text(all, named: "result"), expected + "\n\n" + expected.replacingOccurrences(of: "Family", with: "Work"))
    }

    func testTheMessagesAreReadBack() {
        let messages = ChatLogText.messages(in: expected + "\n\n── notes/a.txt ──\n10:00 Not: one of them")
        XCTAssertEqual(messages.map(\.sender), ["Ana", "Boris Dimov", "Ana"])
        XCTAssertEqual(messages.map(\.text), ["Shall we go\nto the sea?", "Yes: on Friday", "Good"])
        XCTAssertEqual(messages.last?.day, Day(2026, 3, 4))
    }

    func testEveryPassageSaysTheDay() throws {
        let raw = (0..<200).map { "[03.03.26, 18:05:10] Ana: Message \($0) has a few words in it" + ($0 == 90 ? String(repeating: " and more.", count: 100) : "") }
        let text = try XCTUnwrap(ChatLogText.text(raw.joined(separator: "\n"), named: "Family"))
        for passage in EmbeddingService.chunk(text, overlapChars: 0).dropFirst() {
            XCTAssertTrue(passage.hasPrefix("── Tuesday, 3 March 2026 ──\n"), passage)
        }
        let messages = ChatLogText.messages(in: text)
        XCTAssertEqual(messages.count, 200)
        XCTAssertEqual(messages[90].text.components(separatedBy: "and more").count, 101)
    }

    func testOtherFilesAreLeftAlone() {
        for raw in [
            "", "[2026-03-03, 18:05:10] ERROR: No space\n[2026-03-03, 18:05:11] INFO: a\n[2026-03-03, 18:05:12] INFO: b",
            "[2026-03-03 18:05:10] main: a\n[2026-03-03 18:05:11] main: b\n[2026-03-03 18:05:12] main: c",
            "03.03.2026, 10:00 - 11:00 Dentist\n04.03.2026, 10:00 - 11:00 Lunch\n05.03.2026, 10:00 - 11:00 Choir",
            "{\"messages\": [{\"role\": \"user\", \"date\": \"1\", \"from\": \"x\"}]}", "{\"messages\" \"date\" \"from\"", "A note\n- a\n- b"
        ] {
            XCTAssertNil(ChatLogText.text(raw, named: "x"), raw)
        }
    }
}
