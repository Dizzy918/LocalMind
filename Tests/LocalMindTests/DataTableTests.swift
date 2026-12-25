import XCTest
@testable import LocalMind

final class DataTableTests: XCTestCase {
    private let bank = DataTable(name: "Bank", header: ["Date", "Shop", "Category", "Amount"], rows: [
        ["2026-02-27", "LIDL 0423", "Food", "-20.10"],
        ["2026-03-02", "LIDL 0423", "Food", "-30.20"],
        ["2026-03-05", "Café Ana", "Eating out", "-4.50"],
        ["2026-03-09", "Billa", "food", "-10.00"],
        ["2026-03-31", "Employer", "Salary", "1500.00"],
        ["2026-04-01", "LIDL 0423", "Food", "-5.05"],
        ["Total", "", "", "1430.15"],
    ])

    func testColumnsAreTold() {
        XCTAssertEqual(bank.columns.map(\.kind), [.date, .text, .text, .number])
        XCTAssertEqual(bank.rows.count, 6, "a total isn't a row")
        XCTAssertEqual(bank.measures.map(\.name), ["Amount"])
        XCTAssertEqual(bank.bestGroup?.name, "Date")
        let years = DataTable(name: "", header: ["Year", ""], rows: [["2020", "a"], ["2021", "b"], ["2022"]])
        XCTAssertTrue(years.measures.isEmpty)
        let sales = DataTable(name: "", header: ["Year", "Sales"], rows: [["2020", "9"], ["2021", "30"], ["2022", "4"]])
        XCTAssertEqual(sales.bestGroup?.name, "Year")
        XCTAssertEqual(sales.answer(DataQuery(measure: .total, of: 1, by: 0)).groups.map(\.name), ["2020", "2021", "2022"])
        XCTAssertEqual(years.columns[1].name, "Column 2")
        XCTAssertEqual(years.rows[2], ["2022", ""])
    }

    func testTotalsAreExactAndByWhatsAsked() {
        var query = DataQuery(measure: .total, of: 3, by: 0)
        var answer = bank.answer(query)
        XCTAssertEqual(answer.value, Decimal(string: "1430.15"))
        XCTAssertEqual(answer.groups.map(\.name), ["2026-02", "2026-03", "2026-04"])
        XCTAssertEqual(answer.groups[1].value, Decimal(string: "1455.30"))

        query.by = 2
        query.conditions = [.init(column: 3, test: .below, value: "0")]
        answer = bank.answer(query)
        XCTAssertEqual(answer.groups.map(\.name), ["Food", "Eating out"], "food is Food, and the biggest expense leads")
        XCTAssertEqual(answer.groups[0].value, Decimal(string: "-65.35"))
        XCTAssertEqual(answer.groups[0].rows, 4)
        XCTAssertEqual(bank.title(of: query), "Total Amount by Category")
    }

    func testAGroupIsLookedInto() throws {
        let table = DataTable(name: "Spending", header: ["Day", "Shop", "Category", "Amount"], rows: [
            ["2026-03-02", "Lidl", "Food", "10.50"], ["2026-03-14", "Kaufland", "Food", "1200"],
            ["2026-04-01", "Lidl", "Food", "5"], ["2026-04-03", "Arena", "Fun", "20"], ["", "Lidl", "Food", "1"],
        ])
        var query = DataQuery(measure: .total, of: 3, by: 0, part: .month)
        let months = table.answer(query)
        XCTAssertEqual(table.summary(of: query, in: months, locale: Locale(identifier: "en_US")), [
            ["Day", "Total Amount"], ["", "1.00"], ["2026-03", "1210.50"], ["2026-04", "25.00"],
        ])
        XCTAssertNil(table.looking(into: months.groups[0], of: query), "rows without a date")
        let march = try XCTUnwrap(table.looking(into: months.groups[1], of: query))
        XCTAssertEqual(march.part, .day)
        XCTAssertEqual(table.answer(march).groups.map(\.id), ["2026-03-02", "2026-03-14"])
        let day = try XCTUnwrap(table.looking(into: table.answer(march).groups[1], of: march))
        XCTAssertEqual(day.conditions.count, 1)
        XCTAssertEqual(day.by, 1)
        XCTAssertEqual(table.answer(day).value, 1200)
        // Either of two becomes the one.
        query.by = 2
        query.conditions = [.init(column: 2, test: .is, value: "Food"), .init(column: 2, test: .is, value: "Fun")]
        let fun = try XCTUnwrap(table.looking(into: table.answer(query).groups[1], of: query))
        XCTAssertEqual(fun.conditions, [.init(column: 2, test: .is, value: "Fun")])
        XCTAssertEqual(fun.by, 0)
        XCTAssertEqual(table.answer(fun).value, 20)
    }

    func testConditions() {
        func rows(_ column: Int, _ test: DataQuery.Test, _ value: String) -> [Int] {
            bank.matching(DataQuery(conditions: [.init(column: column, test: test, value: value)]))
        }
        XCTAssertEqual(rows(1, .is, "Lidl"), [0, 1, 5], "it's in there, though not all of it")
        XCTAssertEqual(rows(1, .is, "billa"), [3])
        XCTAssertEqual(rows(1, .hasNot, "lidl"), [2, 3, 4])
        XCTAssertEqual(rows(1, .has, "cafe"), [2])
        XCTAssertEqual(rows(0, .is, "March 2026"), [1, 2, 3, 4])
        XCTAssertEqual(rows(0, .is, "march"), [1, 2, 3, 4])
        XCTAssertEqual(rows(0, .above, "2026-03"), [5])
        XCTAssertEqual(rows(0, .below, "2026-03-02"), [0])
        XCTAssertEqual(rows(3, .above, "1,000"), [4])
        XCTAssertEqual(bank.matching(DataQuery(search: "food 2026-03")), [1, 3])
    }

    func testSmallestAndLargestSayWhichRow() {
        XCTAssertEqual(bank.answer(DataQuery(measure: .smallest, of: 3)).found, 1)
        XCTAssertEqual(bank.answer(DataQuery(measure: .largest, of: 3)).value, 1500)
        let none = DataQuery(measure: .total, of: 3, search: "nothing like it")
        XCTAssertNil(bank.answer(none).value)
        XCTAssertEqual(bank.answer(DataQuery(search: "lidl")).value, 3)
        XCTAssertNil(bank.answer(DataQuery(measure: .total, of: 1)).value)
    }

    func testAFilesTextIsRead() throws {
        let text = try XCTUnwrap(SpreadsheetText.delimited("Item,Cost\nTrain,\"13,320\"\nCoffee,\"1,450\"\nMap,500\n", named: "Budget", fileExtension: "csv"))
        let table = try XCTUnwrap(TableQuestions.tables(in: text).compactMap { DataTable($0, file: "Budget") }.first)
        XCTAssertEqual(table.answer(DataQuery(measure: .total, of: 1)).value, 15_270)
    }

    func testTheExampleIsOneToAsk() {
        let table = DataTable.example()
        XCTAssertEqual(table.columns.map(\.kind), [.date, .text, .text, .number])
        XCTAssertGreaterThan(table.rows.count, 100)
        XCTAssertEqual(table.rows.first?[0], "2026-01-01")
        XCTAssertEqual(table.answer(DataQuery(measure: .total, of: 3, by: 0)).groups.map(\.name), (1...6).map { "2026-0\($0)" })
        XCTAssertEqual(table.answer(DataQuery(measure: .total, of: 3, conditions: [.init(column: 1, test: .is, value: "Rent")])).value, 5_460)
    }

    func testAnswersAreWrittenToBeRead() {
        let us = Locale(identifier: "en_US")
        XCTAssertTrue(bank.columns[3].hasCents)
        XCTAssertFalse(DataTable(name: "", header: ["a", "Hours"], rows: [["x", "1.125"], ["y", "2.5"], ["z", "3"]]).columns[1].hasCents)
        XCTAssertEqual(DataAnswer.text(1532.7, cents: true, locale: us), "1,532.70")
        XCTAssertEqual(DataAnswer.text(1532, locale: us), "1,532")
        XCTAssertEqual(DataAnswer.periodName("2026-03", showsYear: true, locale: us), "Mar 2026")
        XCTAssertEqual(DataAnswer.periodName("2026-03-05", showsYear: false, locale: us), "Mar 5")
        XCTAssertEqual(DataAnswer.periodName("2026", showsYear: true, locale: us), "2026")
        XCTAssertTrue(TableChart.isTime("2026-03"))
        XCTAssertFalse(TableChart.isTime("2026-30"))
    }

    func testRowsAreWrittenOut() {
        XCTAssertEqual(DataTable.separated([["a", "b,\"c\""], ["1", "2"]], by: ","), "a,\"b,\"\"c\"\"\"\n1,2\n")
        XCTAssertEqual(DataTable.separated([["a", "b,c"]], by: "\t"), "a\tb,c\n")
    }

    func testWhatAModelSaysIsRead() throws {
        let reply = "<think>hm</think>```\n**SHOW:** total of Amount\nBY: Date (year)\nWHERE: Shop has \"Lidl\"\nWHERE: Amount below 0\nWHERE: none\n```"
        XCTAssertEqual(DataQuestion.read(reply, for: bank), DataQuery(
            measure: .total, of: 3, by: 0, part: .year,
            conditions: [.init(column: 1, test: .has, value: "Lidl"), .init(column: 3, test: .below, value: "0")]
        ))
        XCTAssertEqual(DataQuestion.read("SHOW: rows\nBY: none\nWHERE: Date is March", for: bank)?.conditions.first?.value, "March")
        XCTAssertEqual(DataQuestion.read("SHOW: smallest Amount\nBY: month", for: bank), DataQuery(measure: .smallest, of: 3, by: 0, part: .month))
        XCTAssertNil(DataQuestion.read("I think you spent a lot: about 500 euros.", for: bank))
        let prompt = DataQuestion.prompt("q", about: bank)
        XCTAssertTrue(prompt.contains("- Date: dates, 2026-02-27 to 2026-04-01"))
        XCTAssertTrue(prompt.contains("- Amount: numbers, -30.2 to 1500; what goes out is below zero"))
        XCTAssertTrue(prompt.contains("- Shop: words, such as LIDL 0423; Billa"))
    }

    /// "Food or Fun" is asked in many ways, and each came to nothing or to
    /// the total of every row.
    func testSeveralValuesOfAColumnAreEither() {
        func rows(_ lines: String) -> [Int]? {
            DataQuestion.read("SHOW: total of Amount\nBY: none\n" + lines, for: bank).map(bank.matching)
        }
        XCTAssertEqual(rows("WHERE: Category is Food\nWHERE: Category is Eating out"), [0, 1, 2, 3, 5])
        XCTAssertEqual(rows("WHERE: Category is Food or Eating out"), [0, 1, 2, 3, 5])
        XCTAssertEqual(rows("WHERE: Shop has lidl, billa, or cafe"), [0, 1, 2, 3, 5])
        XCTAssertEqual(rows("WHERE: Category is not Food or Eating out"), [4])
        XCTAssertEqual(rows("WHERE: Date is 2026-02 or 2026-04"), [0, 5])
        XCTAssertEqual(rows("WHERE: Date is 2026\nWHERE: Date is March"), [1, 2, 3, 4], "March of 2026, not either")
        XCTAssertEqual(rows("WHERE: Category is Food\nWHERE: Date is March\nWHERE: Category is Salary"), [1, 3, 4])
    }

    func testRangesTakeInTheirEnds() {
        func rows(_ line: String) -> [Int]? { DataQuestion.read("SHOW: rows\nWHERE: " + line, for: bank).map(bank.matching) }
        XCTAssertEqual(rows("Date from 2026-03-02"), [1, 2, 3, 4, 5])
        XCTAssertEqual(rows("Date >= 2026-03-02"), [1, 2, 3, 4, 5])
        XCTAssertEqual(rows("Date up to 2026-03"), [0, 1, 2, 3, 4])
        XCTAssertEqual(rows("Date is on or before 2026-03-02"), [0, 1])
        XCTAssertEqual(rows("Date between 2026-03-02 and 2026-03-09"), [1, 2, 3])
        XCTAssertEqual(rows("Date from March to April"), [1, 2, 3, 4, 5])
        XCTAssertEqual(rows("Amount is at least €1,500"), [4])
        XCTAssertEqual(rows("Amount below -20 euros"), [0, 1])
        XCTAssertEqual(rows("**\"Shop\"** is \"Billa\" AND Date is March"), [3])
        XCTAssertEqual(rows("Shop=Billa"), [3])
    }

    /// A condition that was left out gave a total of the wrong rows, under
    /// the question.
    func testWhatCantBeLookedUpIsSaid() {
        for line in ["Merchant is Lidl", "Shop above 5", "Date is payday", "Amount above average", "Shop"] {
            XCTAssertNil(DataQuestion.read("SHOW: total of Amount\nWHERE: \(line)", for: bank), line)
        }
        for line in ["none", "None.", "all rows", "-", "", "N/A"] {
            XCTAssertEqual(DataQuestion.read("SHOW: total of Amount\nWHERE: \(line)", for: bank), DataQuery(measure: .total, of: 3), line)
        }
        XCTAssertEqual(DataQuestion.read("SHOW: total rows", for: bank), DataQuery())
        XCTAssertEqual(DataQuestion.read("SHOW: total number of rows\nBY: Shop", for: bank), DataQuery(by: 1))
    }

    func testWhatHasTheMostIsNamed() {
        var query = DataQuery(measure: .total, of: 3, by: 1, conditions: [.init(column: 3, test: .below, value: "0")])
        XCTAssertEqual(bank.leader(of: query, in: bank.answer(query))?.name, "LIDL 0423")
        query = DataQuery(measure: .total, of: 3, by: 0)
        XCTAssertEqual(bank.leader(of: query, in: bank.answer(query))?.id, "2026-03", "though months are in their order")
        query = DataQuery(by: 0, part: .day)
        XCTAssertNil(bank.leader(of: query, in: bank.answer(query)), "none has more than another")
    }

    func testAFollowUpHasWhatWentBefore() {
        let query = DataQuery(measure: .total, of: 3, by: 0, conditions: [.init(column: 1, test: .has, value: "Lidl")])
        XCTAssertEqual(DataQuestion.read(DataQuestion.lines(for: query, about: bank), for: bank), query)
        let followUp = DataQuestion.prompt("And at Billa?", about: bank, after: ("How much did I spend at Lidl?", query))
        XCTAssertTrue(followUp.contains("WHERE: Shop has Lidl"))
        XCTAssertFalse(DataQuestion.prompt("How much did I spend on food in all?", about: bank, after: ("q", query)).contains("Lidl?"))
    }

    func testAShortTableHasNumbersToo() {
        let two = DataTable(name: "", header: ["City", "People"], rows: [["Sofia", "1,240,000"], ["Varna", "330,000"]], counted: ["City", "People"])
        XCTAssertEqual(two.measures.map(\.name), ["People"])
        XCTAssertEqual(two.answer(DataQuery(measure: .total, of: 1)).value, 1_570_000)
        XCTAssertEqual(two.columns[1].numbers.count, 2)
    }

    /// "1.200" in a column of "1.200" and "3,50" is a thousand and more.
    func testACellsNumberIsItsColumns() {
        let german = DataTable(name: "", header: ["Was", "Betrag"], rows: [["Miete", "1.200"], ["Brot", "3,50"], ["Rad", "899,00"]])
        XCTAssertEqual(german.matching(DataQuery(conditions: [.init(column: 1, test: .is, value: "1.200")])), [0])
        XCTAssertEqual(DataTable.separated([["a\nb", "c\td"]], by: "\t"), "a b\tc d\n")
    }

    func testCurrenciesAreNotAddedTogether() {
        let rows = [["Hotel", "200", "EUR"], ["Taxi", "30", "USD"], ["Lunch", "20", "EUR"], ["Museum", "15", "USD"], ["Train", "45", "EUR"]]
        let table = DataTable(name: "Trip", header: ["What", "Amount", "Currency"], rows: rows)
        XCTAssertEqual(table.currency, 2)
        var query = DataQuery(measure: .total, of: 1, by: 0)
        let answer = table.answer(query)
        XCTAssertNil(answer.value)
        XCTAssertTrue(answer.groups.isEmpty)
        XCTAssertEqual(answer.currencies.map(\.name), ["EUR", "USD"])
        XCTAssertEqual(answer.currencies.map(\.value), [265, 45])
        XCTAssertNil(table.leader(of: query, in: answer))

        query.conditions = [.init(column: 2, test: .is, value: "USD")]
        XCTAssertEqual(table.answer(query).value, 45)
        XCTAssertEqual(table.answer(query).groups.count, 2)
        XCTAssertEqual(table.answer(DataQuery()).value, 5, "rows are rows")

        let converted = DataTable(name: "Trip", header: ["What", "Amount (EUR)", "Paid in"], rows: rows)
        XCTAssertEqual(converted.answer(DataQuery(measure: .total, of: 1)).value, 310)
    }
}
