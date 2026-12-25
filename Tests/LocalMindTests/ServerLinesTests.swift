//
//  ServerLinesTests.swift
//  LocalMindTests
//
//  Streamed responses cut into lines and server-sent events.
//

import XCTest
@testable import LocalMind

final class ServerLinesTests: XCTestCase {

    private func lines(_ text: String) -> [String] {
        var splitter = ServerLineSplitter()
        var result = text.utf8.compactMap { splitter.append($0) }
        if let last = splitter.finish() { result.append(last) }
        return result
    }

    private func events(_ text: String) -> [String] {
        var parser = ServerSentEventParser()
        var result = lines(text).compactMap { parser.feed($0) }
        if let last = parser.finish() { result.append(last) }
        return result
    }

    func testTheLastWholeEventsIDAndTheWaitAreKept() {
        var parser = ServerSentEventParser()
        for line in ["id: 7", "retry: 1500", "data:", "", "id: 8", "data: cut"] { _ = parser.feed(line) }
        XCTAssertEqual(parser.lastEventID, "7", "8 never came whole")
        XCTAssertEqual(parser.retry, 1.5)
        XCTAssertNil(parser.feed("retry: soon"))
        XCTAssertEqual(parser.retry, 1.5)
    }

    func testBlankLinesAreKeptAndCarriageReturnsDropped() {
        XCTAssertEqual(lines("a\r\n\r\nb\n\nc"), ["a", "", "b", "", "c"])
        XCTAssertEqual(lines(""), [])
        XCTAssertEqual(lines("é\n"), ["é"])
    }

    func testOnlyALineFeedEndsALine() {
        // JSON may hold these unescaped inside a string.
        let json = "{\"t\":\"a\u{2028}b\u{2029}c\u{85}d\"}"
        XCTAssertEqual(lines(json + "\n"), [json])
    }

    func testEachEventComesOutOnItsOwn() {
        XCTAssertEqual(events("event: message\ndata: {\"a\":1}\n\ndata:{\"b\":2}\n\n"), ["{\"a\":1}", "{\"b\":2}"])
    }

    func testEventsMaySpanLinesAndEndWithTheStream() {
        XCTAssertEqual(events("data: {\ndata: }\n\n: a comment\n\nid: 1\ndata:\n\ndata: last"), ["{\n}", "last"])
    }
}
