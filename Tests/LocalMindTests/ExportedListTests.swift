//
//  ExportedListTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class ExportedListTests: XCTestCase {

    private let agent = #"{"id":"6F1B1E2C-3C1B-4C6E-9B55-0B6B0C8E5A11","name":"Editor","systemPrompt":"Edit."}"#

    func testOneDamagedEntryDoesNotHoldBackTheRest() throws {
        let good = try JSONEncoder().encode([Conversation(title: "One"), Conversation(title: "Two")])
        let text = try XCTUnwrap(String(data: good, encoding: .utf8))
        let damaged = "[{\"id\":\"nonsense\"}," + text.dropFirst()
        let file = try XCTUnwrap(ExportedList<Conversation>(Data(damaged.utf8)))
        XCTAssertEqual(file.items.map(\.title), ["One", "Two"])
        XCTAssertEqual(file.unreadable, 1)
        XCTAssertEqual(file.leftOut, " 1 couldn't be read.")
    }

    func testBothDateFormatsAndASingleItemAreRead() throws {
        let iso = JSONEncoder()
        iso.dateEncodingStrategy = .iso8601
        for encoder in [JSONEncoder(), iso] {
            let chat = Conversation(title: "Dates")
            XCTAssertEqual(ExportedList<Conversation>(try encoder.encode(chat))?.items.map(\.title), ["Dates"])
            let many = try XCTUnwrap(ExportedList<Conversation>(try encoder.encode([chat, chat])))
            XCTAssertEqual(many.items.count, 2)
            XCTAssertEqual(many.leftOut, "")
        }
        XCTAssertEqual(ExportedList<Agent>(Data("[\(agent)]".utf8))?.items.map(\.name), ["Editor"])
    }

    func testOtherFilesAreNotExports() {
        XCTAssertNil(ExportedList<Agent>(Data("[1,2,3]".utf8)))
        XCTAssertNil(ExportedList<Agent>(Data(#"[{"title":"a chat"}]"#.utf8)))
        XCTAssertNil(ExportedList<Agent>(Data("{}".utf8)))
        XCTAssertNil(ExportedList<Agent>(Data()))
    }
}
