//
//  SpreadsheetTextTests.swift
//  LocalMindTests
//
//  The pieces of spreadsheet reading: Excel's date numbers, cell
//  references, number formats and XML escapes.
//

import XCTest
@testable import LocalMind

final class SpreadsheetTextTests: XCTestCase {

    /// A quote written in Word, say. Adding up is what models get wrong.
    func testTablesInADocumentHaveTheirTotals() {
        let quote = "Dear Ana,\nItem | Pieces | Price\nOak table | 1 | 1250.50\nChair | | 80\nLamp | 2 | 40.25\nYours, Boris"
        let text = SpreadsheetText.addingFigures(toTablesIn: quote)
        XCTAssertTrue(text.hasPrefix("Dear Ana,\n\n## Totals of Table 1\n"), text)
        XCTAssertTrue(text.contains("Price: total 1370.75"), text)
        XCTAssertTrue(text.hasSuffix("Oak table | 1 | 1250.50\nChair |  | 80\nLamp | 2 | 40.25\n\nYours, Boris"), text)
        XCTAssertEqual(
            TableQuestions.results(for: "How much is the chair?", in: [text]), ["In Table 1, 1 row mentions “chair”: Price total 80"]
        )
        // Nothing to add up, or perhaps only half of a table.
        for same in ["Home | About | Contact", "Name | City\nAda | London\nBo | Oslo\nCy | Rome\nDi | Bonn",
                     "A | 1\nB | 2\nC | 3\nD | 4\nSecond half\nE | 5\nF | 6\nG | 7\nH | 8"] {
            XCTAssertEqual(SpreadsheetText.addingFigures(toTablesIn: same), same)
        }
    }

    func testExcelDateNumbersBecomeDates() {
        XCTAssertEqual(SpreadsheetText.excelDate(serial: 45292, uses1904: false), "2024-01-01")
        XCTAssertEqual(SpreadsheetText.excelDate(serial: 45292.5, uses1904: false), "2024-01-01 12:00")
        XCTAssertEqual(SpreadsheetText.excelDate(serial: 0.75, uses1904: false), "18:00", "a time alone")
        XCTAssertEqual(SpreadsheetText.excelDate(serial: 45292 + 61.0 / 86_400, uses1904: false), "2024-01-01 00:01:01")
        XCTAssertEqual(SpreadsheetText.excelDate(serial: 43830, uses1904: true), "2024-01-01", "1904 date system")
        XCTAssertNil(SpreadsheetText.excelDate(serial: -1, uses1904: false))
        XCTAssertNil(SpreadsheetText.excelDate(serial: 3_000_000, uses1904: false))
    }

    func testCivilDatesAroundTheEpochAndLeapDays() {
        XCTAssertTrue(SpreadsheetText.civilDate(daysSince1970: 0) == (1970, 1, 1))
        XCTAssertTrue(SpreadsheetText.civilDate(daysSince1970: -1) == (1969, 12, 31))
        XCTAssertTrue(SpreadsheetText.civilDate(daysSince1970: 11_016) == (2000, 2, 29))
    }

    func testCellReferencesGiveColumns() {
        XCTAssertEqual(SpreadsheetText.columnIndex("A1"), 0)
        XCTAssertEqual(SpreadsheetText.columnIndex("Z9"), 25)
        XCTAssertEqual(SpreadsheetText.columnIndex("AA3"), 26)
        XCTAssertEqual(SpreadsheetText.columnIndex("ab12"), 27)
        XCTAssertEqual(SpreadsheetText.columnIndex("XFD1048576"), 16_383)
        XCTAssertNil(SpreadsheetText.columnIndex("12"))
        XCTAssertNil(SpreadsheetText.columnIndex("ABCD1"))
    }

    func testDateFormatsAreToldFromNumberFormats() {
        XCTAssertTrue(SpreadsheetText.isDateFormat("yyyy-mm-dd"))
        XCTAssertTrue(SpreadsheetText.isDateFormat("[$-409]h:mm AM/PM"))
        XCTAssertFalse(SpreadsheetText.isDateFormat("#,##0.00"))
        XCTAssertFalse(SpreadsheetText.isDateFormat("General"))
        XCTAssertFalse(SpreadsheetText.isDateFormat("[Red]0.00"))
        XCTAssertFalse(SpreadsheetText.isDateFormat(#"0.0" days""#), "quoted text isn't a code")
    }

    func testStylesMarkOnlyDateCellFormats() {
        let styles = """
        <styleSheet><numFmts><numFmt numFmtId="164" formatCode="dd/mm/yy"/><numFmt numFmtId="165" formatCode="0.0%"/></numFmts>\
        <cellXfs count="5"><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="164"><alignment/></xf><xf numFmtId="165"/><xf numFmtId="46"/></cellXfs>\
        </styleSheet>
        """
        XCTAssertEqual(SpreadsheetText.dateStyleIndices(styles), [1, 2, 4])
    }

    func testPercentFormatsAreRecognised() {
        let styles = """
        <styleSheet><numFmts><numFmt numFmtId="170" formatCode="0.0%"/><numFmt numFmtId="171" formatCode="0&quot; %&quot;"/></numFmts>\
        <cellXfs><xf numFmtId="0"/><xf numFmtId="9"/><xf numFmtId="170"/><xf numFmtId="171"/><xf numFmtId="14"/></cellXfs></styleSheet>
        """
        XCTAssertEqual(SpreadsheetText.numberKinds(styles), [1: .percent, 2: .percent, 4: .date])
    }

    func testExcelsEastAsianDateFormatsAreDates() {
        let styles = #"<styleSheet><cellXfs><xf numFmtId="0"/><xf numFmtId="31"/><xf numFmtId="57"/><xf numFmtId="49"/></cellXfs></styleSheet>"#
        XCTAssertEqual(SpreadsheetText.numberKinds(styles), [1: .date, 2: .date])
    }

    func testALineNamingTheSeparatorIsNotTheHeader() {
        XCTAssertEqual(SpreadsheetText.delimited("sep=;\r\nName;City\r\nAda;London", named: "people", fileExtension: "csv"),
                       "## Table: people\nName | City\nAda | London")
        XCTAssertEqual(SpreadsheetText.delimited("sep=|\nName|City", named: "people", fileExtension: "csv"),
                       "## Table: people\nName | City")
    }

    func testPercentCellsReadAsPercentages() throws {
        let sheet = #"<worksheet><sheetData><row r="1"><c r="A1" s="1"><v>0.15</v></c><c r="B1" s="1"><v>1</v></c><c r="C1"><v>0.15</v></c></row></sheetData></worksheet>"#
        let text = try XCTUnwrap(SpreadsheetText.xlsx(entries: [
            "xl/styles.xml": #"<styleSheet><cellXfs><xf numFmtId="0"/><xf numFmtId="10"/></cellXfs></styleSheet>"#,
            "xl/worksheets/sheet1.xml": sheet,
        ]))
        XCTAssertEqual(text, "## Sheet: Sheet 1\n15% | 100% | 0.15")
    }

    func testElapsedTimeIsNotReadAsADate() throws {
        let styles = #"<styleSheet><numFmts><numFmt numFmtId="170" formatCode="[h]:mm"/></numFmts><cellXfs><xf numFmtId="0"/><xf numFmtId="170"/><xf numFmtId="46"/><xf numFmtId="20"/></cellXfs></styleSheet>"#
        XCTAssertEqual(SpreadsheetText.numberKinds(styles), [1: .duration, 2: .duration, 3: .date])
        XCTAssertEqual(SpreadsheetText.duration(serial: 40.0 / 24), "40:00:00")
        XCTAssertEqual(SpreadsheetText.duration(serial: -0.0625), "-1:30:00")
        XCTAssertFalse(SpreadsheetText.isDurationFormat("[Red]h:mm"))

        let sheet = #"<worksheet><sheetData><row r="1"><c r="A1" s="1"><v>1.6666666666666667</v></c><c r="B1" s="3"><v>0.5</v></c></row></sheetData></worksheet>"#
        let text = try XCTUnwrap(SpreadsheetText.xlsx(entries: ["xl/styles.xml": styles, "xl/worksheets/sheet1.xml": sheet]))
        XCTAssertEqual(text, "## Sheet: Sheet 1\n40:00:00 | 12:00")
    }

    func testSpacingAndFillCharactersAreNotDateCodes() {
        XCTAssertFalse(SpreadsheetText.isDateFormat("0_d"))
        XCTAssertFalse(SpreadsheetText.isDateFormat("0*s"))
        XCTAssertTrue(SpreadsheetText.isDateFormat("d/m/yy_)"))
    }

    func testPrefixedWorkbooksAreRead() throws {
        let text = try XCTUnwrap(SpreadsheetText.xlsx(entries: [
            "xl/sharedstrings.xml": "<x:sst><x:si><x:t>Rent</x:t></x:si></x:sst>",
            "xl/worksheets/sheet1.xml": #"<x:worksheet><x:sheetData><x:row r="1"><x:c r="A1" t="s"><x:v>0</x:v></x:c><x:c r="B1"><x:v>950</x:v></x:c></x:row></x:sheetData></x:worksheet>"#,
        ]))
        XCTAssertEqual(text, "## Sheet: Sheet 1\nRent | 950")
    }

    func testSeparatorsInsideQuotesDoNotCount() {
        XCTAssertEqual(SpreadsheetText.separator(for: "\"Name, first, last\";Cost\nx;1", fileExtension: "csv"), ";")
    }

    func testFloatingPointNoiseIsTrimmed() {
        XCTAssertEqual(SpreadsheetText.tidyNumber("0.30000000000000004"), "0.3")
        XCTAssertEqual(SpreadsheetText.tidyNumber("1200.5"), "1200.5")
        XCTAssertEqual(SpreadsheetText.tidyNumber("#N/A"), "#N/A")
    }

    func testEntitiesAreDecoded() {
        XCTAssertEqual(
            SpreadsheetText.decodeEntities("a &amp; b &lt;c&gt; &#65;&#x42; &quot;q&apos; &unknown; &"),
            "a & b <c> AB \"q' &unknown; &"
        )
    }

    func testALongSheetRepeatsItsNameAndHeaderInEachBlock() throws {
        let rows = [["Item", "Date", "Cost"]] + (1...200).map { ["Expense number \($0)", "2024-01-01", "\($0 * 10)"] }
        let text = try XCTUnwrap(SpreadsheetText.section(named: "Budget", rows: rows))
        let blocks = text.components(separatedBy: "\n\n")
        XCTAssertGreaterThan(blocks.count, 1)
        for (index, block) in blocks.enumerated() {
            let lines = block.components(separatedBy: "\n")
            XCTAssertEqual(lines[0], index == 0 ? "## Sheet: Budget" : "## Sheet: Budget (continued)")
            XCTAssertEqual(lines[1], "Item | Date | Cost")
            XCTAssertLessThanOrEqual(block.count, 700, "a block fits one knowledge base passage")
        }
        let dataRows = blocks.flatMap { $0.components(separatedBy: "\n").dropFirst(2) }
        XCTAssertEqual(dataRows.count, 200, "every row once")
    }

    func testASheetWithOnlyAHeaderRowIsKept() {
        XCTAssertEqual(SpreadsheetText.section(named: "Empty", rows: [["Name", "Email"]]), "## Sheet: Empty\nName | Email")
        XCTAssertNil(SpreadsheetText.section(named: "Blank", rows: [["", ""], []]))
    }

    func testCSVFieldsKeepQuotedSeparatorsQuotesAndLineBreaks() {
        let rows = SpreadsheetText.delimitedRows(
            "name,note\r\n\"Smith, J\",\"said \"\"hi\"\"\nthen left\"\nLee,\n",
            separator: ","
        )
        XCTAssertEqual(rows, [["name", "note"], ["Smith, J", "said \"hi\"\nthen left"], ["Lee", ""]])
    }

    /// One quote with nothing to close it took the rest of the file.
    func testAQuoteThatNeverClosesIsACharacter() {
        XCTAssertEqual(SpreadsheetText.delimitedRows("a,b\n\"Hello,1\nBye,2\n", separator: ","),
                       [["a", "b"], ["\"Hello", "1"], ["Bye", "2"]])
        XCTAssertEqual(SpreadsheetText.delimitedRows("a,\"x,y\"\n\"b,c", separator: ","), [["a", "x,y"], ["\"b", "c"]])
        XCTAssertEqual(SpreadsheetText.delimitedRows("a,\"", separator: ","), [["a", "\""]])
        let many = Array(repeating: "\"a\"\"", count: 5_001).joined(separator: ",")
        XCTAssertEqual(SpreadsheetText.delimitedRows(many, separator: ",").count, 1)
    }

    func testSpacesBeforeAQuotedFieldAreIgnored() {
        XCTAssertEqual(SpreadsheetText.delimitedRows("1, \"Sofia, Bulgaria\", x", separator: ","), [["1", "Sofia, Bulgaria", " x"]])
    }

    func testATitleAboveTheTableDoesntHideTheSeparator() {
        XCTAssertEqual(SpreadsheetText.separator(for: "Costs 2026\n\nItem;Cost\nRent;1,5", fileExtension: "csv"), ";")
        XCTAssertEqual(SpreadsheetText.separator(for: "\"a;b;c\nd\",e\n", fileExtension: "csv"), ",")
        XCTAssertEqual(SpreadsheetText.separator(for: "Just words", fileExtension: "csv"), ",")
    }

    func testCSVSeparatorIsSniffedFromTheFirstLine() {
        XCTAssertEqual(SpreadsheetText.separator(for: "a,b,c\n1;2", fileExtension: "csv"), ",")
        XCTAssertEqual(SpreadsheetText.separator(for: "Item;Cost\nRent;1,5", fileExtension: "csv"), ";")
        XCTAssertEqual(SpreadsheetText.separator(for: "a\tb\n", fileExtension: "csv"), "\t")
        XCTAssertEqual(SpreadsheetText.separator(for: "a,b", fileExtension: "tsv"), "\t")
    }

    func testSharedStringsKeepEmptyEntriesAndDropPhoneticGuides() {
        let xml = """
        <sst><si><t>One</t></si><si/><si><t/></si>\
        <si><r><t>東京</t></r><rPh sb="0" eb="2"><t>トウキョウ</t></rPh></si></sst>
        """
        XCTAssertEqual(SpreadsheetText.sharedStringTable(xml), ["One", "", "", "東京"])
    }
}
