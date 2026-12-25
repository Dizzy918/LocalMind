//
//  AnswerInserterTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

@MainActor
final class AnswerInserterTests: XCTestCase {
    func testWhatWasCopiedCanBePutBack() {
        let board = NSPasteboard(name: NSPasteboard.Name("LocalMindTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("bold", forType: .string)
        item.setData(Data("<b>bold</b>".utf8), forType: .html)
        board.clearContents()
        board.writeObjects([item])

        let before = AnswerInserter.contents(of: board)
        board.clearContents()
        board.setString("The answer", forType: .string)
        board.clearContents()
        XCTAssertTrue(board.writeObjects(before))
        XCTAssertEqual(board.string(forType: .string), "bold")
        XCTAssertEqual(board.data(forType: .html), Data("<b>bold</b>".utf8))
    }
}
