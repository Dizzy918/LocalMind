import XCTest
@testable import LocalMind

final class ToDoListTests: XCTestCase {
    private func titles(_ answer: String) -> [String] { ToDoList.find(in: answer).map(\.title) }

    func testOnlyTheListThatSaysSo() {
        XCTAssertEqual(titles("""
        The team met about the move.

        ## Main points
        - The lease ends in March
        - Rent goes up

        ## What has to be done
        """.replacingOccurrences(of: "What has to be done", with: "Action items") + """

        - **Ana** books the movers by Friday.
        - Boris: call the [landlord](https://example.com)
            - his number is on the fridge

        ## Open questions
        - Who has the keys?
        """), ["Ana books the movers by Friday", "Boris: call the landlord", "his number is on the fridge"])
    }

    func testOpenBoxesComeFirst() {
        XCTAssertEqual(titles("To do:\n- [ ] Milk\n- [x] Bread\n* [ ] Eggs\n- something else"), ["Milk", "Eggs"])
    }

    func testAnyListWhenNoneSaysSo() {
        XCTAssertEqual(titles("Pack this:\n1. Socks\n2. Passport\n   - in the drawer\n2. socks"), ["Socks", "Passport"])
    }

    func testOtherLanguagesAndNamesInTheList() {
        XCTAssertEqual(titles("**Следващи стъпки**\n- Обади се на Иван\n\n**Решения**\n- Няма"), ["Обади се на Иван"])
        XCTAssertEqual(titles("- **Decided:**\n  - Red paint\n- **To do:**\n  - Buy paint"), ["Buy paint"])
    }

    func testCodeAndProseHaveNone() {
        XCTAssertTrue(titles("Just a sentence.\n```\n- not this\n```").isEmpty)
    }

    #if canImport(EventKit)
    func testWhenItIsDue() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 9)))
        let day = try XCTUnwrap(ToDoDates.due(in: "Send it by January 15, 2027", now: now))
        XCTAssertEqual([day.year, day.month, day.day, day.hour], [2027, 1, 15, nil])
        let hour = try XCTUnwrap(ToDoDates.due(in: "Call on January 15, 2027 at 3:30 PM", now: now))
        XCTAssertEqual([hour.day, hour.hour, hour.minute], [15, 15, 30])
        XCTAssertNil(ToDoDates.due(in: "As agreed on January 15, 2020", now: now))
        XCTAssertNil(ToDoDates.due(in: "Buy paint", now: now))
    }
    #endif
}
