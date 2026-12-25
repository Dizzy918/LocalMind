//
//  TableQuestionsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class TableQuestionsTests: XCTestCase {
    private let bank = SpreadsheetText.delimited("""
    Date,Shop,Category,Amount
    2026-02-03,Lidl Mladost,Food,20.50
    2026-02-10,Whole Foods,Food,31
    2026-03-01,Lidl,Food,10
    2026-03-05,Cinema City,Fun,12
    2026-03-09,LIDL Center,Food,15.25
    2026-03-20,Shell,Car,60
    2026-04-02,Whole Foods,Food,9
    """, named: "bank", fileExtension: "csv") ?? ""

    private func result(_ question: String) -> [String] { TableQuestions.results(for: question, in: [bank]) }

    func testTheRowsAQuestionNamesAreAddedUp() {
        XCTAssertEqual(result("How much did I spend at Lidl?"), ["In bank, 3 rows mention “Lidl”: Amount total 45.75, average 15.25"])
        XCTAssertEqual(result("And at Whole Foods?").first, "In bank, 2 rows mention “Whole” and “Foods”: Amount total 40, average 20")
        XCTAssertEqual(result("what did the cinema cost"), ["In bank, 1 row mentions “cinema”: Amount total 12"])
    }

    func testAQuestionThatIsAfterANumber() {
        for question in ["How much did I spend at Lidl?", "average fare in March", "Колко дадох в Lidl?", "Wie viel war es bei Shell?"] {
            XCTAssertTrue(TableQuestions.asksForFigures(question), question)
        }
        for question in ["Write a poem about a cinema", "Summarize the meeting", "Which file is the lease in?"] {
            XCTAssertFalse(TableQuestions.asksForFigures(question), question)
        }
    }

    /// "Salary November" isn't what was spent on food in November.
    func testTheMonthItselfIsNoName() throws {
        let statement = try XCTUnwrap(SpreadsheetText.delimited("""
        Дата;Описание;Категория;Сума
        05.10.2026;Заплата Октомври;Приход;2850,00
        09.10.2026;KAUFLAND;Храна;-61,35
        02.11.2026;Заплата Ноември;Приход;2850,00
        11.11.2026;LIDL SOFIA;Храна;-92,85
        29.11.2026;KAUFLAND;Храна;-70,15
        """, named: "s", fileExtension: "csv"))
        let found = TableQuestions.results(for: "Колко похарчих за храна през ноември?", in: [statement])
        XCTAssertEqual(found.first, "In s, 2 rows in November mention “храна”: Сума total -163, average -81.5")
        XCTAssertFalse(found.contains { $0.contains("2850") }, "\(found)")
        XCTAssertTrue(TableQuestions.asksForFigures("Кой е най-големият ми разход?"))
        XCTAssertTrue(TableQuestions.asksForFigures("Кое е най-малкото?"))
    }

    func testAMonthNarrowsThem() {
        XCTAssertEqual(result("How much did I spend at Lidl in March?").first,
                       "In bank, 2 rows in March mention “Lidl”: Amount total 25.25, average 12.63")
        XCTAssertEqual(result("What did I spend in March 2026?"), ["In bank, 4 rows in March 2026: Amount total 97.25, average 24.31"])
        XCTAssertEqual(result("What did I spend in March 2025?"), [])
    }

    /// Each used to get what was spent all year, and nothing said so.
    func testMonthsOfABankStatement() throws {
        let german = try XCTUnwrap(SpreadsheetText.delimited("""
        Buchungstag;Empfänger;Betrag;Saldo
        27.02.2026;Lidl;-10,50;1.249,99
        03.03.2026;Lidl;-20,25;1.229,74
        05.03.2026;Shell;-60,00;1.169,74
        09.03.2026;Lidl;-1,75;1.167,99
        """, named: "Konto", fileExtension: "csv"))
        XCTAssertEqual(TableQuestions.results(for: "Wie viel habe ich im März bei Lidl ausgegeben?", in: [german]), [
            "In Konto, 2 rows in March mention “Lidl”: Betrag total -22, average -11",
            "In Konto, 3 rows mention “Lidl” at any time: Betrag total -32.5, average -10.83",
        ])
        // March or April: all it can say is which months it can't tell.
        let unclear = try XCTUnwrap(SpreadsheetText.delimited("""
        Date,Shop,Amount
        03/04/2026,Lidl,10
        04/04/2026,Shell,20
        05/06/2026,Lidl,35
        """, named: "bank", fileExtension: "csv"))
        XCTAssertEqual(TableQuestions.results(for: "How much at Lidl in March?", in: [unclear]),
                       ["In bank, 2 rows mention “Lidl” at any time: Amount total 45, average 22.5"])
    }

    func testLastMonthAndOtherPeriods() {
        // Wednesday, 15 April 2026.
        let today = Date(timeIntervalSince1970: 1_776_254_400)
        func first(_ question: String) -> String { TableQuestions.results(for: question, in: [bank], today: today).first ?? "" }
        XCTAssertEqual(first("How much did I spend at Lidl last month?"),
                       "In bank, 2 rows in March 2026 (last month) mention “Lidl”: Amount total 25.25, average 12.63")
        for question in ["Колко похарчих в Lidl миналия месец?", "Wie viel habe ich letzten Monat bei Lidl ausgegeben?", "Combien chez Lidl le mois dernier ?", "¿Cuánto gasté en Lidl el mes pasado?"] {
            XCTAssertTrue(first(question).contains("(last month) mention “Lidl”: Amount total 25.25"), "\(question): \(first(question))")
        }
        XCTAssertEqual(first("What did I spend this month?"), "In bank, 1 row in April 2026 (this month): Amount total 9")
        XCTAssertEqual(first("What did I spend in Q1?"), "In bank, 6 rows in Q1 2026: Amount total 148.75, average 24.79")
        XCTAssertEqual(first("What did I spend in 2026?"), "In bank, 7 rows in 2026: Amount total 157.75, average 22.54")
        XCTAssertEqual(first("What did I spend in the last 30 days?"), "In bank, 2 rows from 2026-03-16 to 2026-04-15 (the last 30 days): Amount total 69, average 34.5")
        XCTAssertEqual(first("How much at Shell this month?"), "In bank, no rows in April 2026 (this month) mention “Shell”")
        XCTAssertEqual(first("What did I spend last year?"), "")
        XCTAssertEqual(AskedPeriod.periods(in: "Combien ai-je dépensé hier ?", today: today).map(\.first), ["2026-04-14"])
        XCTAssertEqual(AskedPeriod.periods(in: "Wie viel habe ich hier ausgegeben?", today: today), [])
    }

    /// Two years with a March each, and days asked about by their date.
    private let years = SpreadsheetText.delimited("""
    Date,Shop,Amount
    2025-03-11,Lidl,100
    2025-12-20,Billa,70
    2026-01-05,Lidl,11
    2026-02-03,Lidl,20.50
    2026-03-05,Cinema City,12
    2026-03-09,Lidl,15.25
    2026-04-02,Whole Foods,9
    2026-05-02,Lidl,7
    2026-12-19,Lidl,5
    """, named: "years", fileExtension: "csv") ?? ""

    /// "Since March" and "from January to April" got March's total, or
    /// January's and April's; "on 5 March" got the whole month's.
    func testDaysAndStretchesOfTime() {
        let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)) ?? Date()
        func first(_ question: String) -> String { TableQuestions.results(for: question, in: [years], today: today).first ?? "" }
        for (question, expected) in [
            ("How much did I spend on 5 March?", "In years, 1 row on 2026-03-05: Amount total 12"),
            ("How much did I spend on March 5, 2026?", "In years, 1 row on 2026-03-05: Amount total 12"),
            ("How much did I spend on 2026-03-05?", "In years, 1 row on 2026-03-05: Amount total 12"),
            ("Wie viel habe ich am 05.03.2026 ausgegeben?", "In years, 1 row on 2026-03-05: Amount total 12"),
            ("How much did I spend from January to March 2026?", "In years, 4 rows from January 2026 to March 2026: Amount total 58.75, average 14.69"),
            ("Колко похарчих от януари до март 2026?", "In years, 4 rows from January 2026 to March 2026: Amount total 58.75, average 14.69"),
            ("How much did I spend from 5 to 9 March?", "In years, 2 rows from 2026-03-05 to 2026-03-09: Amount total 27.25, average 13.63"),
            ("How much did I spend since March?", "In years, 5 rows from March 2026 on: Amount total 48.25, average 9.65"),
            ("Combien ai-je dépensé depuis mars ?", "In years, 5 rows from March 2026 on: Amount total 48.25, average 9.65"),
            ("How much did I spend before March 2026?", "In years, 4 rows before March 2026: Amount total 201.5, average 50.38"),
            ("How much did I spend in March last year?", "In years, 1 row in March 2025: Amount total 100"),
            ("How much did I spend in March?", "In years, 2 rows in March 2026: Amount total 27.25, average 13.63"),
            ("how much did i spend in may?", "In years, 1 row in May: Amount total 7"),
            ("How much did I spend in Jan 2026?", "In years, 1 row in January 2026: Amount total 11"),
            ("How much did I spend last weekend?", "In years, 1 row from 2026-12-19 to 2026-12-20 (last weekend): Amount total 5"),
            ("How much did I spend in the first quarter?", "In years, 4 rows in Q1 2026: Amount total 58.75, average 14.69"),
        ] {
            XCTAssertEqual(first(question), expected, question)
        }
        // A part of a month that isn't clear, and a day that may be either.
        XCTAssertEqual(first("How much did I spend at the end of March?"), "")
        XCTAssertEqual(first("How much did I spend on 3/5/2026?"), "")
        // The figure of all the rows says that it's not the summer's.
        XCTAssertEqual(first("How much did I spend at Lidl in summer?"),
                       "In years, 6 rows mention “Lidl” at any time: Amount total 158.75, average 26.46")
    }

    func testWordsThatAreNotATime() {
        for question in ["What may I spend?", "How much did Jan pay?", "How much is over 2000 euros?", "How much did I pay Mark?"] {
            XCTAssertTrue(AskedTime(in: question).isEmpty, question)
        }
    }

    /// Euros and dollars used to be added up as if they were the same.
    func testCurrenciesAreNotAddedTogether() throws {
        let text = try XCTUnwrap(SpreadsheetText.delimited("""
        Date,Description,Amount,Currency
        2026-03-01,Lidl,-10.50,EUR
        2026-03-02,Amazon,-20.00,USD
        2026-03-05,Lidl,-5.50,EUR
        2026-04-05,From Ana,50,EUR
        """, named: "card", fileExtension: "csv"))
        XCTAssertTrue(text.contains("Amount: total EUR 34 (3 rows, 50 above zero, -16 below), USD -20 (1 row), not to be added together"), text)
        XCTAssertFalse(text.contains("Total Amount by"), text)
        XCTAssertEqual(TableQuestions.results(for: "How much did I spend in March?", in: [text]),
                       ["In card, 3 rows in March: Amount total EUR -16 (2 rows), USD -20 (1 row)"])
    }

    func testRowsLeftOut() {
        XCTAssertEqual(result("How much did I spend without Lidl?"), ["In bank, 4 rows without “Lidl”: Amount total 112, average 28"])
        XCTAssertEqual(result("How much did I spend on food in March except at Lidl?"), [])
        XCTAssertEqual(TableQuestions.results(for: "And in February?", after: ["How much did I spend without Lidl?"], in: [bank]),
                       ["In bank, 1 row in February without “Lidl”: Amount total 31"])
        XCTAssertEqual(result("Wie viel habe ich im März ohne Shell ausgegeben?"), ["In bank, 3 rows in March without “Shell”: Amount total 37.25, average 12.42"])
    }

    /// The month's total was given for a shop that's nowhere in the table.
    func testAShopThatIsNotThere() {
        XCTAssertEqual(result("How much did I spend at Tesco in March?"),
                       ["In bank, 4 rows in March, none of which mentions “Tesco”: Amount total 97.25, average 24.31"])
        XCTAssertEqual(result("Wie viel habe ich im März bei Tesco ausgegeben?"),
                       ["In bank, 4 rows in March, none of which mentions “Tesco”: Amount total 97.25, average 24.31"])
        XCTAssertEqual(result("Колко похарчих в Лидл?"), ["In bank, 3 rows mention “Лидл”: Amount total 45.75, average 15.25"])
    }

    func testTheBiggestOfThem() {
        let march = "In bank, 4 rows in March: Amount total 97.25, average 24.31, highest 60 (2026-03-20, Shell, Car), lowest 10 (2026-03-01, Lidl, Food)"
        for question in ["What was my biggest expense in March?", "Коя е най-голямата ми покупка през март?", "Was war meine größte Ausgabe im März?", "Quelle a été ma plus grosse dépense en mars ?"] {
            XCTAssertTrue(TableQuestions.asksForFigures(question), question)
            XCTAssertEqual(result(question), [march], question)
        }
        XCTAssertFalse(result("What did I spend in March?").joined().contains("highest"))
    }

    func testAFollowUpIsAboutWhatWasAskedBefore() {
        let first = "How much did I spend at Lidl in March?"
        func result(_ question: String, _ earlier: [String]) -> String {
            TableQuestions.results(for: question, after: earlier, in: [bank]).first ?? ""
        }
        XCTAssertEqual(result("And in February?", [first]), "In bank, 1 row in February mentions “Lidl”: Amount total 20.5")
        XCTAssertEqual(result("А през февруари?", ["Колко похарчих в Lidl през март?"]), "In bank, 1 row in February mentions “Lidl”: Amount total 20.5")
        XCTAssertEqual(result("And at Shell?", [first]), "In bank, 1 row in March mentions “Shell”: Amount total 60")
        XCTAssertEqual(result("And in February?", [first, "And at Shell?"]), "In bank, no rows in February mention “Shell”")
        XCTAssertEqual(result("And in February?", [first, "Thanks!"]), "In bank, 1 row in February mentions “Lidl”: Amount total 20.5")
        // A question of its own.
        XCTAssertEqual(result("What did I spend in February?", [first]), "In bank, 2 rows in February: Amount total 51.5, average 25.75")
        for other in ["Thanks!", "Why is that?", "Say it in German"] { XCTAssertEqual(result(other, [first]), "", other) }
        XCTAssertEqual(result("And in March?", ["Write a poem about Lidl"]), "In bank, 4 rows in March: Amount total 97.25, average 24.31")
    }

    func testMonthsInOtherLanguages() {
        for question in [
            "Колко похарчих в Lidl през март?", "Wie viel habe ich im März bei Lidl ausgegeben?", "¿Cuánto gasté en Lidl en marzo de 2026?",
            "Combien ai-je dépensé chez Lidl en mars ?", "Сколько я потратил в Lidl в марте?", "Ile wydałem w Lidl w marcu?",
            "Πόσα ξόδεψα στο Lidl τον Μάρτιο;", "Kolik jsem utratil v Lidl v březnu?", "Mennyit költöttem márciusban, Lidl?",
        ] {
            XCTAssertTrue(TableQuestions.asksForFigures(question), question)
            let first = result(question).first ?? ""
            XCTAssertTrue(first.contains("in March") && first.hasSuffix("Amount total 25.25, average 12.63"), "\(question): \(first)")
        }
        XCTAssertEqual(result("What did the Mars bar from Lidl cost?"), ["In bank, 3 rows mention “Lidl”: Amount total 45.75, average 15.25"])
    }

    func testQuestionsThatNameNoRowsGetNothing() {
        XCTAssertEqual(result("What is this file about?"), [])
        XCTAssertEqual(result("What's the total amount?"), [])
        XCTAssertEqual(result("How much did I spend at Kaufland?"), [])
        XCTAssertEqual(TableQuestions.results(for: "Lidl", in: ["Lidl is a shop.\n1 | 2"]), [])
    }

    func testTheColumnsAQuestionNamesComeFirst() {
        let text = SpreadsheetText.delimited("Name,A,B,C,Fare\nAnn Lee,1,5,3,10\nBo Lee,4,1,9,20\nCy Orr,2,8,4,60", named: "trip", fileExtension: "csv") ?? ""
        XCTAssertEqual(TableQuestions.results(for: "What was the average fare for the Lees?", in: [text]),
                       ["In trip, 2 rows mention “Lees”: A total 5, average 2.5; B total 6, average 3; Fare total 30, average 15"])
    }

    /// Half of a table would add up to half of the money.
    func testATableThatWasCutShortIsNotAddedUp() {
        XCTAssertEqual(TableQuestions.results(for: "Lidl?", in: [bank]).count, 1)
        let lines = bank.components(separatedBy: "\n")
        XCTAssertEqual(TableQuestions.results(for: "Lidl?", in: [lines.dropLast(2).joined(separator: "\n")]), [])
        XCTAssertEqual(TableQuestions.results(for: "Lidl?", in: [bank + "\n[… 900 more characters not included]"]), [])
    }

    /// A long table is written in blocks that repeat its name and header.
    /// A Pages letter goes on after its table, and an email or a zip archive
    /// has files after the spreadsheet.
    func testWhatComesAfterATableIsNotARowOfIt() {
        let letter = "Dear Ana,\n\n" + bank + "\n\nLidl was cheaper last year.\nBoris\n\n── notes.txt ──\nLidl | Amount\n9 | 9"
        XCTAssertEqual(
            TableQuestions.results(for: "How much did I spend at Lidl?", in: [letter]),
            ["In bank, 3 rows mention “Lidl”: Amount total 45.75, average 15.25"]
        )
    }

    func testEveryBlockOfALongTableCounts() {
        let rows = [["Who", "Paid"]] + (1...300).map { [$0.isMultiple(of: 3) ? "Maria" : "Person \($0)", "\($0 % 7 + 1).5"] }
        let text = SpreadsheetText.delimited(rows.map { $0.joined(separator: ",") }.joined(separator: "\n"), named: "dues", fileExtension: "csv") ?? ""
        XCTAssertEqual(TableQuestions.tables(in: text).map(\.rows.count), [300])
        let expected = stride(from: 3, through: 300, by: 3).reduce(Decimal(0)) { $0 + Decimal($1 % 7) + 1.5 }
        XCTAssertEqual(TableQuestions.results(for: "How much did Maria pay?", in: [text]).first?.hasPrefix("In dues, 100 rows mention “Maria”: Paid total \(expected)"), true)
    }
}
