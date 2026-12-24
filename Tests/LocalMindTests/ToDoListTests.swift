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
        """), ["Ana books the movers by Friday", "Boris: call the landlord"])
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

    func testDetailsAndPeople() {
        XCTAssertEqual(titles("## Next steps\n1. **Book the venue**\n   - Call three places\n2. Send *invites*"), ["Book the venue", "Send invites"])
        XCTAssertEqual(titles("## To do\n- **Ana:**\n  - book movers\n  - order boxes\n- **Ben:**\n  - call Eva"), ["Ana: book movers", "Ana: order boxes", "Ben: call Eva"])
        XCTAssertEqual(titles("**Action items:**\n\nHere is what's left:\n- a\n- b\n\n## Done\n- z"), ["a", "b"])
        XCTAssertEqual(titles("- [] Buy milk\n- [ ] Buy bread"), ["Buy milk", "Buy bread"])
        XCTAssertEqual(titles("To do:\n- ~~Old one~~\n- New one"), ["New one"])
    }

    func testATableOfThem() {
        XCTAssertEqual(titles("""
        | # | Task | Owner | Due | Status |
        |---|---|---|---|---|
        | 1 | Book movers | Ana | Friday | Open |
        | 2 | **Order** desks | Ben | 5 May | Done |
        | 3 | Tell the bank | - | | Not done |
        """), ["Book movers (Ana, Friday)", "Tell the bank"])
        XCTAssertEqual(titles("## Next steps\n| | Owner |\n|---|---|\n| Paint | Ana |"), ["Paint (Ana)"])
        XCTAssertEqual(titles("| Year | Costs |\n|---|---|\n| 2020 | 4 |"), [])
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
        let noon = try XCTUnwrap(ToDoDates.due(in: "Lunch on January 15, 2027 at 12:00 PM", now: now))
        XCTAssertEqual(noon.hour, 12)
        // The dots of a date aren't a time.
        if let dotted = ToDoDates.due(in: "Send it by 12.01.2027", now: now) { XCTAssertNil(dotted.hour) }
    }
    #endif
}
