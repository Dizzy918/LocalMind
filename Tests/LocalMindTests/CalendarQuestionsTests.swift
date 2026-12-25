//
//  CalendarQuestionsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class CalendarQuestionsTests: XCTestCase {
    /// Thursday, 24 December 2026, noon in Sofia.
    private let today = Date(timeIntervalSince1970: 1_798_106_400)
    private let sofia = TimeZone(identifier: "Europe/Sofia") ?? .gmt

    private let events = """
    BEGIN:VEVENT
    DTSTART:20270114T080000Z
    DTEND:20270114T084500Z
    SUMMARY:Dentist
    LOCATION:Vitosha 10
    END:VEVENT
    BEGIN:VEVENT
    DTSTART:20260610T080000Z
    SUMMARY:Dentist
    END:VEVENT
    BEGIN:VEVENT
    UID:choir
    DTSTART;TZID=Europe/Sofia:20260106T190000
    DTEND;TZID=Europe/Sofia:20260106T210000
    SUMMARY:Choir practice
    RRULE:FREQ=WEEKLY;BYDAY=TU
    EXDATE;TZID=Europe/Sofia:20270105T190000
    END:VEVENT
    BEGIN:VEVENT
    UID:choir
    RECURRENCE-ID;TZID=Europe/Sofia:20261229T190000
    DTSTART;TZID=Europe/Sofia:20261230T190000
    DTEND;TZID=Europe/Sofia:20261230T210000
    SUMMARY:Choir practice
    END:VEVENT
    BEGIN:VEVENT
    DTSTART;VALUE=DATE:20201226
    SUMMARY:Ana's birthday
    RRULE:FREQ=YEARLY
    END:VEVENT
    BEGIN:VEVENT
    DTSTART;VALUE=DATE:20261230
    DTEND;VALUE=DATE:20270103
    SUMMARY:Skiing in Bansko
    END:VEVENT
    BEGIN:VTODO
    SUMMARY:Pay the tax
    DUE;VALUE=DATE:20261228
    END:VTODO
    """

    private var text: String {
        CalendarAndContactsText.calendar("BEGIN:VCALENDAR\nX-WR-CALNAME:Home\n\(events)\nEND:VCALENDAR", today: today, timeZone: sofia) ?? ""
    }

    private func answer(_ question: String, after earlier: [String] = [], attached: Bool = false) -> [String] {
        CalendarQuestions.results(for: question, after: earlier, in: [text], attached: attached, today: today, timeZone: sofia, firstWeekday: 2)
    }

    /// Each was about the one day it names, or the weekend to come.
    func testFromADayAndBeforeIt() {
        func said(_ question: String) -> [String] {
            CalendarQuestions.periods(in: question, today: today, timeZone: sofia, firstWeekday: 2).map(\.name)
        }
        XCTAssertEqual(said("What do I have from 3 to 9 May?"), ["from Monday, 3 May 2027 to Sunday, 9 May 2027"])
        XCTAssertEqual(said("What do I have between 28 December and 5 January?"), ["from Monday, 28 December 2026 to Tuesday, 5 January 2027"])
        XCTAssertEqual(said("What's on from Monday to Wednesday?"), ["from Monday, 28 December 2026 to Wednesday, 30 December 2026"])
        XCTAssertEqual(said("Do I have anything until Sunday?"), ["until Sunday, 27 December 2026"])
        XCTAssertEqual(said("What do I have after Christmas?"), ["in the 30 days after Friday, 25 December 2026"])
        XCTAssertEqual(said("What do I have the day after tomorrow?"), ["on 2026-12-26 (the day after tomorrow)"])
        XCTAssertEqual(said("What did I do the day before yesterday?"), ["on 2026-12-22 (the day before yesterday)"])
        XCTAssertEqual(said("What did I do last weekend?"), ["from 2026-12-19 to 2026-12-20 (last weekend)"])
        XCTAssertEqual(said("What do I have this weekend?"), ["from 2026-12-26 to 2026-12-27 (the weekend)"])
        XCTAssertEqual(said("What do I have the week after next?").first?.hasSuffix("(the week after next)"), true)
        XCTAssertEqual(said("What do I have in two weeks?").first?.hasSuffix("(in 2 weeks)"), true)
        XCTAssertEqual(said("Какво имам след 3 дни?"), ["on 2026-12-27 (in 3 days)"])
        XCTAssertEqual(answer("When is my dentist checkup?").first?.contains("Dentist"), true)
        XCTAssertEqual(said("What do I have on the 8th?"), ["on Friday, 8 January 2027"])
        XCTAssertEqual(said("what do i have in may?"), ["in May 2027"])
        // The eighth of January, or the first of August, and not all year.
        XCTAssertEqual(said("What do I have on 1/8/2027?"), [])
    }

    func testTheDaysAsked() {
        XCTAssertEqual(answer("What do I have on 30 December?"), [
            "In the calendar Home, on Wednesday, 30 December 2026: Wednesday, 30 December 2026 to Saturday, 2 January 2027: Skiing in Bansko; "
                + "Wednesday, 30 December 2026, 19:00 to 21:00: Choir practice",
        ])
        XCTAssertEqual(answer("Am I free on Saturday?"), ["In the calendar Home, on Saturday, 26 December 2026: Saturday, 26 December 2026: Ana's birthday"])
        XCTAssertEqual(answer("Do I have anything on tomorrow?"), ["Nothing in the calendar Home on 2026-12-25 (tomorrow)"])
        // Moved from Tuesday to Wednesday, and left out a week later.
        XCTAssertEqual(answer("Any meetings on 5 January 2027?"), ["Nothing in the calendar Home on Tuesday, 5 January 2027"])
        XCTAssertEqual(answer("Any meetings on 12 January 2027?"), ["In the calendar Home, on Tuesday, 12 January 2027: Tuesday, 12 January 2027, 19:00 to 21:00: Choir practice"])
    }

    func testPeriodsInManyLanguages() {
        for question in ["What's on next week?", "Какво имам следващата седмица?", "Was habe ich nächste Woche?", "Qu'est-ce que j'ai la semaine prochaine ?",
                         "¿Qué tengo la próxima semana?", "Что у меня на следующей неделе?", "Any appointments from 28 December to 3 January?"] {
            let found = answer(question).joined()
            for event in ["to do, Pay the tax", "Skiing in Bansko", "30 December 2026, 19:00 to 21:00: Choir practice"] {
                XCTAssertTrue(found.contains(event), "\(question): \(found)")
            }
            XCTAssertFalse(found.contains("Dentist"), question)
            XCTAssertFalse(found.contains("birthday"), question)
        }
        XCTAssertTrue(answer("What appointments do I have in January?").joined().contains("Dentist (Vitosha 10)"))
        XCTAssertTrue(answer("Wann bin ich am Freitag frei?", attached: true).joined().contains("25 December 2026"))
    }

    func testAnEventByItsName() {
        XCTAssertEqual(answer("When is my next dentist appointment?"), [
            "In the calendar Home, about “dentist”: Thursday, 14 January 2027, 10:00 to 10:45: Dentist (Vitosha 10); "
                + "the last before today was Wednesday, 10 June 2026, 11:00: Dentist",
        ])
        XCTAssertTrue(answer("When is Ana's birthday?").joined().contains("Saturday, 26 December 2026: Ana's birthday"))
        XCTAssertEqual(answer("When is choir practice next week?"), [
            "In the calendar Home, from 2026-12-28 to 2027-01-03 (next week): Wednesday, 30 December 2026, 19:00 to 21:00: Choir practice",
        ])
        XCTAssertTrue(answer("What's my next appointment?").joined().hasPrefix("Next in the calendar Home: Saturday, 26 December 2026: Ana's birthday; "))
    }

    func testFollowUps() {
        XCTAssertTrue(answer("And on Saturday?", after: ["What do I have tomorrow?"]).joined().contains("birthday"))
        XCTAssertEqual(answer("And on Saturday?"), [])
        XCTAssertEqual(answer("And on Saturday?", after: ["Write a poem about tomorrow"]), [])
    }

    func testOtherQuestionsAreLeftAlone() {
        for question in ["When was the Battle of Hastings?", "How much did I spend last month?", "What should I cook tomorrow?", "Write a poem about Friday",
                         "What's the weather next week?", "Hello", "When does the next train leave?", "Help me write an email for next week", "What events happened in 1948?",
                         "Write a news report about an event that happened last week."] {
            XCTAssertEqual(answer(question), [], question)
        }
    }

    func testRepeats() throws {
        func days(_ rule: String, _ first: String, _ count: Int = 4) throws -> [String] {
            let event = CalendarQuestions.Event(
                title: "", first: try XCTUnwrap(Day(first)), last: try XCTUnwrap(Day(first)), time: "", rule: try XCTUnwrap(CalendarQuestions.rule(from: rule), rule)
            )
            return CalendarQuestions.days(of: event, from: event.first, to: event.first + 4_000).prefix(count).map { "\($0.parts.year)-\($0.parts.month)-\($0.parts.day)" }
        }
        XCTAssertEqual(try days("every 2 weeks on Tuesday and Thursday", "2027-01-05"), ["2027-1-5", "2027-1-7", "2027-1-19", "2027-1-21"])
        XCTAssertEqual(try days("every month on the last Friday, 3 times in all", "2027-01-29"), ["2027-1-29", "2027-2-26", "2027-3-26"])
        XCTAssertEqual(try days("every month", "2027-01-31"), ["2027-1-31", "2027-3-31", "2027-5-31", "2027-7-31"])
        XCTAssertEqual(try days("every month on day last", "2027-01-31", 3), ["2027-1-31", "2027-2-28", "2027-3-31"])
        XCTAssertEqual(try days("every year", "2024-02-29", 3), ["2024-2-29", "2028-2-29", "2032-2-29"])
        XCTAssertEqual(try days("every day until Thursday, 7 January 2027, but not on Wednesday, 6 January 2027", "2027-01-05"), ["2027-1-5", "2027-1-7"])
        XCTAssertNil(CalendarQuestions.rule(from: "every month by the rule FREQ=MONTHLY;BYDAY=MO,TU;BYSETPOS=-1"))
    }

    func testDaysAreCountedRight() {
        for number in stride(from: -200_000, through: 200_000, by: 37) {
            let day = Day(1970, 1, 1) + number
            let parts = day.parts
            XCTAssertEqual(Day(parts.year, parts.month, parts.day), day)
        }
        XCTAssertEqual(Day(2026, 12, 24).said, "Thursday, 24 December 2026")
        XCTAssertEqual(Day("2026-11-31"), Day(2026, 11, 30))
    }
}
