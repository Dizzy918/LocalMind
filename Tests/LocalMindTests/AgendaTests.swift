import XCTest
@testable import LocalMind

final class AgendaTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Sofia")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    private var agenda: Agenda {
        Agenda(
            events: [
                .init(key: "a", title: "Dentist", start: at(14, 10), end: at(14, 10, 45), place: "Vitosha 10"),
                .init(key: "b", title: "Standup", start: at(14, 10, 30), end: at(14, 11), people: ["Ana", "Boris"]),
                .init(key: "c", title: "Holiday", start: at(14), end: at(15), isAllDay: true),
                .init(key: "d", title: "Skiing\nin Bansko", start: at(16), end: at(18), isAllDay: true),
                .init(key: "e", title: "Party", start: at(15, 22), end: at(16, 2))
            ],
            tasks: [
                .init(id: "1", title: "Pay the rent", due: at(12)),
                .init(id: "2", title: "Call Ana", due: at(14, 17), hasTime: true),
                .init(id: "3", title: "Later", due: at(20)),
                .init(id: "4", title: "Some day")
            ]
        )
    }

    func testWhatIsOnADay() {
        XCTAssertEqual(agenda.events(on: at(14, 9), calendar: calendar).map(\.title), ["Holiday", "Dentist", "Standup"])
        XCTAssertEqual(agenda.events(on: at(16), calendar: calendar).map(\.key), ["d", "e"])
        XCTAssertEqual(agenda.events(on: at(18), calendar: calendar).map(\.title), [], "a whole day ends as the next begins")
        XCTAssertEqual(agenda.tasks(on: at(14), now: at(14, 9), calendar: calendar).map(\.title), ["Pay the rent", "Call Ana"])
        XCTAssertEqual(agenda.tasks(on: at(20), now: at(14, 9), calendar: calendar).map(\.title), ["Later"])
    }

    func testClashes() {
        let clashes = Agenda.clashes(among: agenda.events(on: at(14), calendar: calendar))
        XCTAssertEqual(clashes.map { [$0.0.title, $0.1.title] }, [["Dentist", "Standup"]])
    }

    /// The live calendar is asked about like an exported one.
    func testQuestionsAreLookedUp() {
        let text = agenda.text(named: "Mine", timeZone: zone)
        func ask(_ question: String) -> [String] {
            CalendarQuestions.results(for: question, in: [text], today: at(13, 9), timeZone: zone, firstWeekday: 2)
        }
        let tomorrow = ask("What do I have tomorrow?").joined()
        for expected in ["10:00 to 10:45: Dentist (Vitosha 10)", "Standup", "Holiday", "17:00: to do, Call Ana"] {
            XCTAssertTrue(tomorrow.contains(expected), "\(expected) in \(tomorrow)")
        }
        XCTAssertTrue(ask("Am I free on Saturday?").joined().contains("Skiing in Bansko"))
        XCTAssertTrue(ask("When is my next dentist appointment?").joined().contains("14 January 2027"))
        XCTAssertEqual(ask("Write a poem about the sea"), [])
    }

    func testTheBriefingSaysWhatWasWorkedOut() throws {
        let prompt = try XCTUnwrap(agenda.briefing(on: at(14), now: at(14, 10, 35), calendar: calendar))
        XCTAssertTrue(prompt.contains("Thursday, 14 January 2027, today. It is 10:35 now."))
        XCTAssertTrue(prompt.contains("10:00 to 10:45: Dentist, at Vitosha 10 (going on now)"))
        XCTAssertTrue(prompt.contains("Dentist and Standup are at the same time"))
        XCTAssertTrue(prompt.contains("Pay the rent (late)"))
        XCTAssertTrue(prompt.contains("Call Ana by 17:00"))
        XCTAssertNil(agenda.briefing(on: at(25), now: at(14), calendar: calendar))
    }

    func testTheCallInAnInvitation() {
        XCTAssertEqual(Agenda.call(in: ["Room 4", "Agenda: https://example.com/a and join at <https://us02web.zoom.us/j/123?pwd=x>."])?.absoluteString, "https://us02web.zoom.us/j/123?pwd=x")
        XCTAssertNil(Agenda.call(in: ["https://example.com"]))
    }

    func testAnEntrysTitleIsWhatIsntTheTime() {
        func title(_ text: String, _ when: String) -> String { QuickEntry.title(of: text, without: text.range(of: when)!) }
        XCTAssertEqual(title("lunch with Ana tomorrow at 1pm", "tomorrow at 1pm"), "Lunch with Ana")
        XCTAssertEqual(title("Dentist on 5 May at 10:00", "5 May at 10:00"), "Dentist")
        XCTAssertEqual(title("tomorrow at 9 call the bank", "tomorrow at 9"), "Call the bank")
        XCTAssertEqual(title("Tomorrow", "Tomorrow"), "")
    }
}
