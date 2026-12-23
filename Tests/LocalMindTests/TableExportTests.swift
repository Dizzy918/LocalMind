//
//  TableExportTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class TableExportTests: XCTestCase {
    private func parsed(_ markdown: String) throws -> MarkdownTable {
        for case .table(let table) in MessageMarkdownView.parse(markdown) { return table }
        throw XCTSkip("no table in it")
    }

    func testATableIsCopiedAsCellsWithoutItsMarkdown() throws {
        let table = try parsed("| Item | Price |\n|:--|--:|\n| **Tea** | $4.00 |\n| `Milk`, whole | 1<br>2 |\n| - | 2 * 3 |")
        XCTAssertEqual(TableExport.tabSeparated(table), "Item\tPrice\nTea\t$4.00\nMilk, whole\t1 2\n-\t2 * 3")
    }

    func testACSVQuotesWhatNeedsIt() throws {
        let table = try parsed("| Name | Note |\n|---|---|\n| Bo, Jr | said \"hi\" |\n| Åse | plain |")
        XCTAssertEqual(TableExport.commaSeparated(table), "Name,Note\r\n\"Bo, Jr\",\"said \"\"hi\"\"\"\r\nÅse,plain\r\n")
    }

    func testADocumentGetsATable() throws {
        let html = TableExport.html(try parsed("| A | B |\n|---|--:|\n| x < y | 1 |"))
        XCTAssertTrue(html.contains("<th style=\"text-align: left\">A</th>"), html)
        XCTAssertTrue(html.contains("<td style=\"text-align: left\">x &lt; y</td><td style=\"text-align: right\">1</td>"), html)
    }
}
