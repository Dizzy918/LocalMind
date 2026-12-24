//
//  OldExcelTextTests.swift
//  LocalMindTests
//

import Foundation
import XCTest
@testable import LocalMind

final class OldExcelTextTests: XCTestCase {
    private static func number(_ value: Int, _ count: Int) -> [UInt8] { CompoundFileTests.number(value, count) }
    private static func record(_ type: Int, _ content: [UInt8]) -> [UInt8] { number(type, 2) + number(content.count, 2) + content }
    private static func double(_ value: Double) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value.bitPattern >> ($0 * 8)) } }
    private static func cell(_ row: Int, _ column: Int, _ format: Int) -> [UInt8] { number(row, 2) + number(column, 2) + number(format, 2) }

    /// Letters of one byte each, after how many there are.
    private static func string(_ text: String, count: Int = 2) -> [UInt8] {
        var bytes = number(text.utf8.count, count)
        bytes.append(0)
        bytes += Array(text.utf8)
        return bytes
    }

    static var book: [UInt8] {
        let start = record(0x809, number(0x600, 2) + number(5, 2) + number(0, 12))
        let end = record(0x0A, [])

        // Formats: plain, Excel's own date, a percentage of the file's.
        var head = start
        head += record(0x41E, number(170, 2) + string("0.0%"))
        for format in [0, 14, 170] {
            head += record(0xE0, number(0, 2) + number(format, 2) + number(0, 16))
        }
        // The third text is cut in two, and goes on with two bytes a letter.
        var strings = number(4, 4) + number(4, 4)
        strings += string("Day")
        strings += string("Amount")
        strings += number(6, 2)
        strings.append(0)
        strings += Array("Caf".utf8)
        head += record(0xFC, strings)
        var rest: [UInt8] = [1]
        rest += CompoundFileTests.wide("é Ж")
        rest += string("Share")
        head += record(0x3C, rest)

        var sheet = start
        for (column, text) in [0, 1, 3].enumerated() {
            sheet += record(0xFD, cell(0, column, 0) + number(text, 4))
        }
        // 14 March 2024, 1234.5 and 12.5%.
        sheet += record(0x203, cell(1, 0, 1) + double(45_365))
        sheet += record(0x203, cell(1, 1, 0) + double(1234.5))
        sheet += record(0x203, cell(1, 2, 2) + double(0.125))
        sheet += record(0xFD, cell(2, 0, 0) + number(2, 4))
        // 7.25 as 725 hundredths and -3, squeezed.
        var numbers = cell(2, 1, 0)
        numbers += number(725 << 2 | 3, 4)
        numbers += number(0, 2)
        numbers += number(-3 << 2 | 2, 4)
        numbers += number(2, 2)
        sheet += record(0xBD, numbers)
        // A formula that gives a text.
        let result: [UInt8] = [0, 0, 0, 0, 0, 0, 0xFF, 0xFF]
        sheet += record(0x06, cell(3, 0, 0) + result + number(0, 6))
        sheet += record(0x207, string("Done"))
        sheet += end

        // Where the sheet starts, what kind it is, and its name.
        let name = string("Costs", count: 1)
        let sheetStart = head.count + 4 + 6 + name.count + end.count
        head += record(0x85, number(sheetStart, 4) + number(0, 2) + name)
        return head + end + sheet
    }

    static var workbook: Data { CompoundFileTests.container([("Workbook", book)]) }

    func testAnOldWorkbooksCellsAreRead() throws {
        let text = try XCTUnwrap(OldExcelText.text(Self.workbook, named: "File"))
        XCTAssertTrue(
            text.hasSuffix("## Sheet: Costs\nDay | Amount | Share\n2024-03-14 | 1234.5 | 12.5%\nCafé Ж | 7.25 | -3\nDone"), text
        )
        XCTAssertFalse(OldExcelText.isPasswordProtected(Self.workbook))
    }

    func testAWorkbookWithAPasswordIsSaidToHaveOne() {
        var book = Self.record(0x809, Self.number(0x600, 2))
        book += Self.record(0x2F, [1, 0])
        book += Self.record(0x0A, [])
        let locked = CompoundFileTests.container([("Workbook", book)])
        XCTAssertNil(OldExcelText.text(locked, named: "File"))
        XCTAssertTrue(OldExcelText.isPasswordProtected(locked))
    }

    /// Banks and shops export these under the name of Excel.
    func testWhatIsOnlyCalledExcelIsRead() {
        let page = """
        <html><head><title>x</title></head><body><table><tr><th colspan=2>Name</th><th>Sum</th></tr>
        <tr><td>Bread &amp; butter<td></td><td>4.20</td></tr></table></body></html>
        """
        XCTAssertEqual(OldExcelText.text(Data(page.utf8), named: "Bill"), "## Sheet: Bill\nName |  | Sum\nBread & butter |  | 4.20")
        XCTAssertEqual(OldExcelText.text(Data("A\tB\n1\tx".utf8), named: "Tabs"), "## Table: Tabs\nA | B\n1 | x")
        let xml = """
        <?xml version="1.0"?><Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet" xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">
        <Worksheet ss:Name="May"><Table><Row><Cell><Data ss:Type="String">When</Data></Cell><Cell ss:Index="3"><Data ss:Type="String">What</Data></Cell></Row>
        <Row><Cell><Data ss:Type="DateTime">2024-05-02T00:00:00.000</Data></Cell><Cell ss:Index="3"><Data ss:Type="String">Rent</Data></Cell></Row></Table></Worksheet></Workbook>
        """
        XCTAssertEqual(OldExcelText.text(Data(xml.utf8), named: "Report"), "## Sheet: May\nWhen |  | What\n2024-05-02 |  | Rent")
    }
}
