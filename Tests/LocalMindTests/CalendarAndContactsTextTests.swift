//
//  CalendarAndContactsTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class CalendarAndContactsTextTests: XCTestCase {
    private func calendar(_ events: String) throws -> String {
        let sofia = try XCTUnwrap(TimeZone(identifier: "Europe/Sofia"))
        return CalendarAndContactsText.calendar("BEGIN:VCALENDAR\r\nX-WR-CALNAME:Home\r\n" + events.replacingOccurrences(of: "\n", with: "\r\n") + "\r\nEND:VCALENDAR\r\n", today: Date(timeIntervalSince1970: 1_798_106_400), timeZone: sofia) ?? ""
    }

    func testEventsAreInOrderWithTheirTimesHere() throws {
        let text = try calendar("""
        BEGIN:VEVENT
        DTSTART;TZID=GMT Standard Time:20270301T183000
        DURATION:PT1H30M
        SUMMARY:Concert\\, with Ana
        END:VEVENT
        BEGIN:VEVENT
        DTSTART:20270114T080000Z
        DTEND:20270114T084500Z
        SUMMARY:Dentist
        LOCATION:Vitosha 10\\nSofia
        DESCRIPTION:Bring the X-rays and the card of the insur
         ance.\\n\\nFloor 3.
        ATTENDEE;CN="Petrova, Ana":mailto:ana@example.com
        BEGIN:VALARM
        DESCRIPTION:Reminder
        END:VALARM
        END:VEVENT
        """)
        XCTAssertEqual(text, """
        # Calendar: Home

        Thursday, 14 January 2027, 10:00 to 10:45: Dentist
        Place: Vitosha 10, Sofia
        With: Petrova, Ana
        Notes: Bring the X-rays and the card of the insurance.
        Floor 3.

        Monday, 1 March 2027, 20:30 to 22:00: Concert, with Ana
        """)
    }

    func testWholeDaysAndRepeats() throws {
        let text = try calendar("""
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20270705
        DTEND;VALUE=DATE:20270717
        SUMMARY:Holiday
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20260503
        DTEND;VALUE=DATE:20260504
        SUMMARY:Ana's birthday
        RRULE:FREQ=YEARLY
        END:VEVENT
        BEGIN:VEVENT
        DTSTART:20260105T170000Z
        SUMMARY:Choir
        STATUS:CANCELLED
        RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;UNTIL=20270630T000000Z
        EXDATE:20260203T170000Z
        END:VEVENT
        BEGIN:VEVENT
        DTSTART:20260106T170000Z
        SUMMARY:Rent
        RRULE:FREQ=MONTHLY;BYDAY=-1FR;COUNT=10
        END:VEVENT
        BEGIN:VTODO
        SUMMARY:Pay the tax
        DUE;VALUE=DATE:20270430
        END:VTODO
        """)
        for line in ["Monday, 5 July 2027 to Friday, 16 July 2027 (all day): Holiday", "Sunday, 3 May 2026 (all day): Ana's birthday\nRepeats every year",
                     "Monday, 5 January 2026, 19:00: Choir (cancelled)\nRepeats every 2 weeks on Tuesday and Thursday until Wednesday, 30 June 2027, but not on Tuesday, 3 February 2026",
                     "Repeats every month on the last Friday, 10 times in all", "To do: Pay the tax, due Friday, 30 April 2027"] {
            XCTAssertTrue(text.contains(line), "\(line)\nnot in\n\(text)")
        }
        XCTAssertNil(CalendarAndContactsText.calendar("BEGIN:VCALENDAR\nEND:VCALENDAR"))
        XCTAssertNil(CalendarAndContactsText.calendar("Not a calendar: at all"))
    }

    func testContacts() {
        let text = CalendarAndContactsText.contacts("""
        BEGIN:VCARD
        VERSION:3.0
        N:Petrova;Ana;;Dr.;
        FN:Dr. Ana Petrova
        ORG:Example Ltd;Sales
        TEL;type=CELL;type=VOICE;type=pref:+359 88 123 4567
        item1.EMAIL;type=INTERNET:ana@example.com
        item1.X-ABLabel:_$!<School>!$_
        ADR;type=HOME:;;Vitosha 10;Sofia;;1000;Bulgaria
        BDAY;X-APPLE-OMIT-YEAR=1604:1604-05-03
        NOTE:Likes tea.\\n\\nMet in 2019\\; sings.
        PHOTO;ENCODING=b;TYPE=JPEG:/9j/4AAQSkZJRg
         ABAQAAAQABAAD
        END:VCARD
        BEGIN:VCARD
        VERSION:2.1
        N;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D0=98=D0=B2=D0=B0=D0=BD=D0=BE=D0=B2;=
        =D0=98=D0=B2=D0=B0=D0=BD;;;
        TEL;CELL:0888 111 222
        BDAY:19800212
        END:VCARD
        """)
        XCTAssertEqual(text, """
        Dr. Ana Petrova
        Company: Example Ltd, Sales
        Phone (mobile): +359 88 123 4567
        Email (school): ana@example.com
        Address (home): Vitosha 10, 1000, Sofia, Bulgaria
        Birthday: 3 May
        Note: Likes tea.
        Met in 2019; sings.

        Иван Иванов
        Phone (mobile): 0888 111 222
        Birthday: 12 February 1980
        """)
    }
}
