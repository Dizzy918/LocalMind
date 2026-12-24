//
//  PageAddressesTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class PageAddressesTests: XCTestCase {
    private func found(_ text: String) -> [String] {
        PageAddresses.find(in: text).map(\.absoluteString)
    }

    func testPagesNamedInAMessage() {
        XCTAssertEqual(found("Summarize https://example.com/news/today."), ["https://example.com/news/today"])
        XCTAssertEqual(found("What does www.example.com say?"), ["https://www.example.com"])
        XCTAssertEqual(
            found("Compare https://a.example/one, (https://b.example/two) and https://a.example/one"),
            ["https://a.example/one", "https://b.example/two"]
        )
        XCTAssertEqual(found("https://a.example https://b.example https://c.example https://d.example").count, PageAddresses.limit)
    }

    func testWhatIsNoPageToRead() {
        for text in [
            "", "Fix README.md on example.com", "Write to me@example.com", "Why won't http://localhost:3000 load?",
            "Is http://192.168.1.10/admin my router?", "https://example.com/cat.png", "ftp://example.com/file",
            "What does this do?\n```\nfetch(\"https://api.example.com/v1\")\n```"
        ] {
            XCTAssertEqual(found(text), [], text)
        }
    }

    func testAPagesNameLeavesOutWhatIsNoise() throws {
        XCTAssertEqual(PageAddresses.name(of: try XCTUnwrap(URL(string: "https://www.example.com/"))), "example.com")
        XCTAssertEqual(PageAddresses.name(of: try XCTUnwrap(URL(string: "https://example.com/a/b?utm=1"))), "example.com/a/b")
    }

    func testAddressesInATitleAreShort() {
        for (text, title) in [
            ("What is new in https://www.swift.org/atom.xml and https://github.com/a/b/releases.atom?",
             "What is new in swift.org/atom.xml and github.com/a/b/releases.atom?"),
            ("Read https://example.com/ now", "Read example.com now"),
            ("Read https://example.com.", "Read example.com."),
            ("(see https://example.com/a?utm=1&b=2)", "(see example.com/a)"),
            ("No address, just words/slashes", "No address, just words/slashes")
        ] {
            XCTAssertEqual(PageAddresses.shortening(text), title)
        }
        XCTAssertEqual(Conversation.provisionalTitle(from: "Sum up https://www.example.com/news"), "Sum up example.com/news")
    }

    func testTheModelIsToldAPageWasNotRead() {
        XCTAssertNotNil(PageAddresses.note(for: "Summarize https://example.com/news"))
        XCTAssertNil(PageAddresses.note(for: "Summarize this"))
        let read = ComposerAttachment.message(
            text: "Summarize https://example.com/news",
            attachments: [ComposerAttachment(name: "News", fullText: "It rained.")]
        )
        XCTAssertNil(PageAddresses.note(for: read))
    }
}
