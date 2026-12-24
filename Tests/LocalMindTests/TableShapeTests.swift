import XCTest
@testable import LocalMind

final class TableShapeTests: XCTestCase {
    func testATableWithoutNames() {
        let text = SpreadsheetText.delimited("""
        18.09.2017;HOFER DANKT 0527;18.09.2017;-33,87;EUR
        18.09.2017;LIDL DANKT 0391;16.09.2017;-24,11;EUR
        02.10.2017;GEHALT;02.10.2017;1.878,20;EUR
        """, named: "konto", fileExtension: "csv") ?? ""
        XCTAssertTrue(text.contains("Amount: total 1820.22 (1878.2 above zero, -57.98 below)"), text)
        XCTAssertTrue(text.contains("## Table: konto\nDate | Text | Date 2 | Amount | Text 2\n18.09.2017 | HOFER DANKT 0527 |"), text)
        XCTAssertEqual(
            TableQuestions.results(for: "How much did I spend in September 2017?", in: [text]).first,
            "In konto, 2 rows in September 2017: Amount total -57.98, average -28.99"
        )
        XCTAssertEqual(TableShape.arranged([["27 Feb 2018", "UMC", "7.80"]]).rows.first, ["Date", "Text", "Amount"])
    }

    func testLinesAboveATableAndUnderAnEntry() {
        let text = SpreadsheetText.delimited("""
        Account details for:,FRANK Account 666
        Available Balance,"6,666.66"
        Transaction History
        Transaction date,Value date,Description,Withdrawals,Deposits
        18/04/2018,18/04/2018,DEBIT PURCHASE,6.66,
        ,,UBER EATS,,
        17/04/2018,17/04/2018,CASH,60.00,
        16/04/2018,16/04/2018,DEBIT PURCHASE,5.00,
        ,,MCDONALD'S,,
        """, named: "april", fileExtension: "csv") ?? ""
        XCTAssertTrue(text.hasPrefix("Above april:\nAccount details for: | FRANK Account 666\nAvailable Balance | 6,666.66\nTransaction History\n\n## Totals of april\n"), text)
        XCTAssertTrue(text.contains("Withdrawals: total 71.66"), text)
        XCTAssertEqual(TableQuestions.results(for: "How much did I spend at Uber?", in: [text]).count, 1)
        XCTAssertTrue(TableQuestions.results(for: "How much did I spend at Uber?", in: [text]).first?.hasSuffix("Withdrawals total 6.66") == true)
    }

    func testLinesAsWideAsTheTableAreAboveIt() {
        let text = SpreadsheetText.delimited("""
        Bank code : 1001010101;Agency Code : 10000;Download start date : 01/04/2020;Download end date : 02/04/2020;;
        Account Number : 08088804068;Account Name : Owner;: EUR;;;
        Balance at end of period;;;;+31070,11;
        Date;Operation Number;Label;Debit;Credit;Detail
        01/04/20;OP 1;LABEL 1;-50,00;;DETAILS 1
        01/04/20;OP 2;LABEL 2;-100,00;;CLIENTS X
        02/04/20;OP 3;LABEL 3;-80,68;;DETAILS 2
        02/04/20;OP 4;LABEL 4;;1300,00;DETAILS 3
        Balance at start of period;;;;+30000,77;
        """, named: "april", fileExtension: "csv") ?? ""
        XCTAssertTrue(text.contains("Debit: total -230.68"), text)
        XCTAssertTrue(text.contains("all 4 rows"), text)
        XCTAssertTrue(text.contains("## Table: april\nDate | Operation Number"), text)
        XCTAssertFalse(text.contains("31300.77"), text)
    }

    func testOrdinaryTablesStayAsTheyAre() {
        for rows in [
            [["Item", "Cost"], ["Rent", "900.00"], ["Power", "60.50"]],
            [["Item", "2026-01-01", "2026-02-01"], ["Rent", "900", "900"], ["Power", "60", "50"]],
            [["Version", "1.25"], ["Author", "Ana"], ["Pages", "12"]],
            [["Item", "", "Cost"], ["Rent", "2024-01-01", "1200.5"], ["Total", "", "0.3", "TRUE"]],
            [["Rent", "900"]], [["Food"], ["", "Bread", "2"], ["", "Milk", "3"]], [["a", "b", "c"], ["1", "2", "3"], ["", "x", ""], ["4", "5", "6"]]
        ] where rows[0].count > 1 {
            XCTAssertEqual(TableShape.arranged(rows).rows, rows)
            XCTAssertEqual(TableShape.arranged(rows).above, [])
        }
    }
}
