//
//  StatementLinesTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class StatementLinesTests: XCTestCase {
    private func answers(_ question: String, _ text: String) -> [String] { TableQuestions.results(for: question, in: [text]) }

    private let english = """
    First Bank  Statement of account  March 2026
    Date Description Paid out Paid in Balance
    01/03/2026 Opening balance 1,000.00
    02/03/2026 CARD PAYMENT LIDL 412 20.50 979.50
    Sofia Mladost
    05/03/2026 SALARY ACME LTD 2,100.00 3,079.50
    14/03/2026 CARD PAYMENT CINEMA CITY 12.00 3,067.50
    [Page 2]
    20/03/2026 CARD PAYMENT LIDL 88 15.25 3,052.25
    Closing balance 3,052.25
    """

    func testABalanceTellsWhatCameInAndWentOut() throws {
        let table = try XCTUnwrap(StatementLines.table(in: english))
        XCTAssertEqual(table.header, ["Date", "Description", "Money out", "Money in"])
        XCTAssertEqual(table.rows, [
            ["2026-03-02", "CARD PAYMENT LIDL 412 Sofia Mladost", "20.5", ""], ["2026-03-05", "SALARY ACME LTD", "", "2100"],
            ["2026-03-14", "CARD PAYMENT CINEMA CITY", "12", ""], ["2026-03-20", "CARD PAYMENT LIDL 88", "15.25", ""]
        ])
        XCTAssertEqual(answers("How much did I spend at Lidl?", english), ["In the statement, 2 rows mention “Lidl”: Money out total 35.75, average 17.88"])
    }

    func testTheLatestFirstAndSpacesInNumbers() throws {
        let french = """
        Relevé de compte 2026
        28/03 CB LECLERC 31 45,10 1 204,90
        10/03 VIREMENT SALAIRE 1 150,00 1 250,00
        02/03 CB SNCF 60,00 100,00
        Solde précédent 160,00
        """
        let table = try XCTUnwrap(StatementLines.table(in: french))
        XCTAssertEqual(table.rows, [
            ["2026-03-28", "CB LECLERC 31", "45.1", ""], ["2026-03-10", "VIREMENT SALAIRE", "", "1150"], ["2026-03-02", "CB SNCF", "60", ""]
        ])
    }

    func testAmountsWithTheirSignsNeedNoBalance() throws {
        let german = """
        Kontoauszug 3/2026
        02.03. 03.03. REWE SAGT DANKE -20,50 EUR
        05.03. 05.03. Gehalt +2.100,00 EUR
        14.03. 16.03. REWE Berlin -15,25 EUR
        Neuer Saldo 3.052,25 EUR
        """
        XCTAssertEqual(answers("Wie viel habe ich bei Rewe ausgegeben?", german), ["In the statement, 2 rows mention “Rewe”: Amount total -35.75, average -17.88"])
        // The salary isn't taken off what was spent.
        XCTAssertEqual(answers("Wie viel habe ich im März ausgegeben?", german), ["In the statement, 3 rows in March: Amount total 2064.25 (2100 above zero, -35.75 below), average 688.08"])
        let card = "Mar 2 WHOLE FOODS 31.00\nMar 9 PAYMENT THANK YOU 50.00 CR\nMar 12 SHELL 60.10\nMar 15 WHOLE FOODS 9.00"
        let table = try XCTUnwrap(StatementLines.table(in: card))
        XCTAssertEqual(table.header, ["Date", "Description", "Money out", "Money in"])
        XCTAssertEqual(table.rows[1], ["Mar 9", "PAYMENT THANK YOU", "", "50"])
    }

    /// An exact figure has to be right, so where it can't be told, there's none.
    func testNothingIsSaidWhereTheNumbersDontProveIt() {
        // Without signs or a balance, what came in looks like what went out.
        XCTAssertNil(StatementLines.table(in: "02/03/2026 LIDL 20.50\n05/03/2026 SALARY 2,100.00\n09/03/2026 LIDL 15.25"))
        // A line is missing, or one was misread.
        XCTAssertNil(StatementLines.table(in: english.replacingOccurrences(of: "14/03/2026", with: "x")))
        XCTAssertNil(StatementLines.table(in: english.replacingOccurrences(of: "15.25", with: "15.26")))
        // Nor what there was before the first line.
        XCTAssertNil(StatementLines.table(in: english.replacingOccurrences(of: "1,000.00", with: "")))
        XCTAssertNil(StatementLines.table(in: english + "\n[… 300 more characters not included]"))
        XCTAssertFalse(StatementLines.mayBeIn("Version 1.25\nChapter 2.10 The harbour was quiet that year\n12.30"))
    }
}
