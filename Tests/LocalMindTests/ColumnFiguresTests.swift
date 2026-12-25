//
//  ColumnFiguresTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class ColumnFiguresTests: XCTestCase {
    func testAColumnThatSaysWhichWayTheMoneyWent() {
        let rows = [["Datum", "Naam", "Af Bij", "Bedrag"], ["2026-03-01", "Lidl", "Af", "20,50"], ["2026-03-05", "Acme", "Bij", "2100,00"], ["2026-03-20", "Lidl", "Af", "15,25"], ["2026-04-01", "Lidl", "Af", "7,00"], ["2026-04-02", "Shell", "Af", "3,00"]]
        let lines = ColumnFigures.lines(rows: rows, commaGroups: false)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Bedrag: total 2145.75 (Af 45.75, Bij 2100), average") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("2026-03 2135.75 (3 rows, average 711.92, Af 35.75, Bij 2100), 2026-04 10 (2 rows, average 5)") }, "\(lines)")
        let text = SpreadsheetText.described(named: "ing", rows: rows) ?? ""
        XCTAssertEqual(
            TableQuestions.results(for: "Hoeveel heb ik in maart uitgegeven?", in: [text]).first,
            "In ing, 3 rows in March: Bedrag total 2135.75 (Af 35.75, Bij 2100), average 711.92"
        )
        XCTAssertNil(ColumnFigures.directions(in: [["Male", "Female"], ["C", "D", "E"], ["", ""]]))
    }

    func testWhatCameInIsToldFromWhatWentOut() {
        let rows = [["Date", "Amount"], ["2026-03-01", "-20.50"], ["2026-03-05", "2100"], ["2026-03-20", "-15.25"], ["2026-04-01", "-7"], ["2026-04-02", "-3"]]
        let lines = ColumnFigures.lines(rows: rows, commaGroups: false)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Amount: total 2054.25 (2100 above zero, -45.75 below), average") }, "\(lines)")
        XCTAssertEqual(lines.last, "Total Amount by month: 2026-03 2064.25 (3 rows, average 688.08, 2100 above zero, -35.75 below), 2026-04 -10 (2 rows, average -5)")
    }

    func testDatesAsBanksWriteThem() {
        let day = "2026-03-14"
        for cell in ["14.03.2026", "14.3.2026 г.", "14/03/2026", "3/14/26", "14.03.26", "14 Mar 2026", "14-Mar-2026", "March 14, 2026",
                     "14. März 2026", "14 март 2026", "20260314", "2026/03/14", "2026-03-14 10:20", "14.03.2026 10:20"] {
            XCTAssertEqual(ColumnFigures.days(in: [cell, ""]), [day, ""], cell)
        }
        // One of them says which number the month is, for them all.
        XCTAssertEqual(ColumnFigures.days(in: ["03/04/2026", "03/25/2026"]), ["2026-03-04", "2026-03-25"])
        XCTAssertEqual(ColumnFigures.days(in: ["03/04/2026", "25/03/2026"]), ["2026-04-03", "2026-03-25"])
        for unclear in [["03/04/2026"], ["13/04/2026", "04/13/2026"], ["1.4.22"], ["555-12-3456"], ["14.03.2026", "Total"], ["12"], [""], ["31/31/2026"]] {
            XCTAssertNil(ColumnFigures.days(in: unclear), "\(unclear)")
        }
    }

    func testDaysWithoutMarksAreNotAddedUp() {
        let rows = [["Datum", "Betrag"], ["20260314", "5"], ["20260401", "7"], ["20260402", "9"]]
        XCTAssertFalse(ColumnFigures.lines(rows: rows).contains { $0.hasPrefix("Datum") })
    }

    private func lines(_ csv: String, separator: Character = ",") -> [String] {
        ColumnFigures.lines(rows: SpreadsheetText.delimitedRows(csv, separator: separator), commaGroups: separator == ",")
    }

    func testAColumnIsAddedUp() {
        XCTAssertEqual(lines("Item,Cost\nRent,900\nFood,310.50\nBus,49.10"), [
            "Worked out exactly from all 3 rows, so there is no need to add them up:",
            "Cost: total 1259.6, average 419.87, lowest 49.1 (Bus), highest 900 (Rent)",
        ])
    }

    func testTotalsByKindAndByMonth() {
        let csv = """
        Date,Kind,Amount
        2026-01-03,Food,10
        2026-01-09,Fun,5
        2026-02-01,Food,20
        2026-02-11,Food,1.5
        """
        XCTAssertEqual(lines(csv).suffix(2), [
            "Total Amount by month: 2026-01 15 (2 rows, average 7.5), 2026-02 21.5 (2 rows, average 10.75)",
            "Total Amount by Kind: Food 31.5 (3 rows, average 10.5), Fun 5",
        ])
    }

    /// A total already in the table doubled everything.
    func testRowsOfTotalsAreLeftOut() {
        let csv = "Item,Cost\nRent,900\nFood,300\nSubtotal,1200\nBus,50\nGrand Total,1250"
        XCTAssertTrue(lines(csv)[1].hasPrefix("Cost: total 1250, "), lines(csv)[1])
        XCTAssertEqual(lines("Item,Cost\nНаем,10\nОбяд,2\nКафе,3\nОбщо,15").first?.contains("all 3 rows"), true)
    }

    func testNumbersAreReadAsTheirColumnWritesThem() {
        XCTAssertEqual(ColumnFigures.values(in: ["1,234.50", "$99", "(40)", "-", "€5"], commaGroups: true), nil, "two currencies")
        XCTAssertEqual(ColumnFigures.values(in: ["$1,234.50", "$99", "($40)", "-"], commaGroups: true), [1234.5, 99, -40, nil])
        XCTAssertEqual(ColumnFigures.values(in: ["1.234,50 €", "99 €", "−3,5 €"], commaGroups: false), [1234.5, 99, -3.5])
        XCTAssertEqual(ColumnFigures.values(in: ["12,50 лв.", "3 лв.", "1 200,00 лв."], commaGroups: false), [12.5, 3, 1200])
        XCTAssertEqual(ColumnFigures.values(in: ["1,234", "20", "3"], commaGroups: true), [1234, 20, 3])
        XCTAssertEqual(ColumnFigures.values(in: ["1,234,567", "2", "3"], commaGroups: false), [1_234_567, 2, 3])
    }

    /// No total is better than one a thousand times too small.
    func testAColumnThatCouldBeReadTwoWaysIsLeftAlone() {
        XCTAssertNil(ColumnFigures.values(in: ["1.200", "850", "2.300"], commaGroups: false))
        XCTAssertNil(ColumnFigures.values(in: ["1,200", "850", "2,300"], commaGroups: false))
        XCTAssertNil(ColumnFigures.values(in: ["1,5", "2.5", "3"], commaGroups: true))
        XCTAssertNil(ColumnFigures.values(in: ["12 kg", "300 g", "1 kg"], commaGroups: true))
        XCTAssertNil(ColumnFigures.values(in: ["007", "12", "13"], commaGroups: true))
        XCTAssertNil(ColumnFigures.values(in: ["1", "2", "about 3"], commaGroups: true))
        XCTAssertNil(ColumnFigures.values(in: ["1.2.3", "10.0.0.1", "4"], commaGroups: true))
    }

    func testNumbersThatNameSomethingAreNotAddedUp() {
        XCTAssertEqual(lines("Customer ID,Year,Name\n17,2024,a\n40,2025,b\n12,2026,c"), [])
        XCTAssertEqual(lines("Place,Name\n1,a\n2,b\n3,c"), [], "a running count")
        XCTAssertEqual(lines("Name,City\na,x\nb,y\nc,z"), [])
        XCTAssertEqual(lines("4,5\n6,7\n8,9\n1,2"), [], "no names for the columns")
        XCTAssertEqual(lines("Item,Cost\na,1\nb,9"), [], "two rows are easily read")
    }

    func testPercentagesAreAveragedOnly() {
        XCTAssertEqual(lines("Class,Passed\nA,50%\nB,75%\nC,100%").last,
                       "Passed: average 75%, lowest 50% (A), highest 100% (C)")
    }

    func testOnlyAColumnThatTellsTheRowsApartNamesThem() {
        XCTAssertEqual(lines("Sex,Tip\nMale,3\nMale,5\nFemale,9\nFemale,4\nMale,1")[1],
                       "Tip: total 22, average 4.4, lowest 1, highest 9")
    }

    func testATitleAboveTheTableAndYearsAsColumns() {
        XCTAssertEqual(lines("Costs in Sofia\n\nItem,2024,2025\nRent,10,20\nFood,5,\nBus,1,2\nGym,4,5").suffix(2), [
            "2024: total 20, average 5, lowest 1 (Bus), highest 10 (Rent)",
            "2025: total 27, average 9, lowest 2 (Bus), highest 20 (Rent), 3 values",
        ])
    }

    func testTheTotalsComeBeforeTheTable() throws {
        let text = try XCTUnwrap(SpreadsheetText.delimited("Item;Cost\nRent;900,5\nFood;300\nBus;50", named: "Budget", fileExtension: "csv"))
        XCTAssertTrue(text.hasPrefix("## Totals of Budget\n"), text)
        XCTAssertTrue(text.contains("total 1250.5"), text)
        XCTAssertTrue(text.hasSuffix("\n\n## Table: Budget\nItem | Cost\nRent | 900,5\nFood | 300\nBus | 50"), text)
    }

    /// A sum nobody gave a name, at the bottom, counted everything twice, and
    /// a row of averages was one more pupil.
    func testRowsThatAddUpTheOthers() {
        let items = [["Item", "Qty", "Price"], ["Apples", "2", "3.50"], ["Pears", "1", "2.25"], ["Milk", "4", "1.10"], ["", "", "6.85"]]
        XCTAssertTrue(ColumnFigures.lines(rows: items).contains { $0.hasPrefix("Price: total 6.85,") })
        // Only a number, but not their sum.
        XCTAssertEqual(ColumnFigures.withoutTotals([["Apples", "3.50"], ["Pears", "2.25"], ["Milk", "1.10"], ["", "9"]]).count, 4)
        let marks = [["Pupil", "Maths"], ["Ana", "80"], ["Boris", "70"], ["Max", "90"], ["Average", "80"]]
        XCTAssertTrue(ColumnFigures.lines(rows: marks).contains { $0.hasPrefix("Maths: total 240, average 80,") })
    }

    func testNumbersOfInvoicesAreNotAddedUp() {
        XCTAssertNil(ColumnFigures.number("INV 1023", decimal: "."))
        XCTAssertEqual(ColumnFigures.number("EUR 1023", decimal: "."), 1023)
    }
}
