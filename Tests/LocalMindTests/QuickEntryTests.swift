import XCTest
@testable import LocalMind

final class QuickEntryTests: XCTestCase {
    private let calendar = Calendar.current
    private var today: Date { calendar.startOfDay(for: Date()) }
    private func day(_ count: Int) -> Date { calendar.date(byAdding: .day, value: count, to: today)! }

    @MainActor
    func testWhatsTypedSaysWhen() throws {
        let lunch = try XCTUnwrap(MacCalendar.entry(from: "lunch with Ana tomorrow at 1pm", on: today))
        XCTAssertEqual(lunch.title, "Lunch with Ana")
        XCTAssertTrue(lunch.hasTime)
        XCTAssertEqual(lunch.date, calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day(1)))

        let milk = try XCTUnwrap(MacCalendar.entry(from: "Buy milk", on: day(3)))
        XCTAssertEqual(milk, QuickEntry(title: "Buy milk", date: day(3), hasTime: false))

        // On the day that's shown, not today.
        let call = try XCTUnwrap(MacCalendar.entry(from: "Call the bank at 5pm", on: day(2)))
        XCTAssertEqual(call.title, "Call the bank")
        XCTAssertEqual(call.date, calendar.date(bySettingHour: 17, minute: 0, second: 0, of: day(2)))

        let rent = try XCTUnwrap(MacCalendar.entry(from: "Pay the rent tomorrow", on: today))
        XCTAssertEqual(rent.title, "Pay the rent")
        XCTAssertFalse(rent.hasTime)
        XCTAssertEqual(rent.date, day(1))
    }
}
