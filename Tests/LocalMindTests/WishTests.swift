//
//  WishTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

/// Agents and automations made from a sentence: what's read from replies as
/// real small models wrote them.
final class WishTests: XCTestCase {

    // MARK: Agents and tools

    func testAnAgentIsReadFromAReply() {
        let outline = AgentOutline(reading: """
        Name: German Coach
        Emoji: 🇩🇪
        Tagline: Practise German and learn from mistakes.
        Instructions: You are a patient German teacher.
        First answer in German: keep it short.

        Then list the mistakes.
        """)
        XCTAssertEqual(outline.name, "German Coach")
        XCTAssertEqual(outline.emoji, "🇩🇪")
        XCTAssertEqual(outline.tagline, "Practise German and learn from mistakes")
        XCTAssertEqual(outline.instructions, "You are a patient German teacher.\nFirst answer in German: keep it short.\n\nThen list the mistakes.")
    }

    func testBoldLabelsACodeBlockAndValuesUnderTheirLabels() {
        let outline = AgentOutline(reading: """
        ```
        **Name:** "Chef"
        **Emoji**: 🍳 (cooking)
        **Tagline:** Dinner from what's there
        **Instructions:**
        You suggest dinners.
        ```
        """)
        XCTAssertEqual(outline, AgentOutline(name: "Chef", emoji: "🍳", tagline: "Dinner from what's there", instructions: "You suggest dinners."))
    }

    func testAReplyStillComingInFillsWhatThereIs() {
        XCTAssertEqual(AgentOutline(reading: "Name: Ch"), AgentOutline(name: "Ch"))
        XCTAssertEqual(AgentOutline(reading: "Name: Chef\nEmoji: 🍳\nTag"), AgentOutline(name: "Chef", emoji: "🍳"))
        XCTAssertEqual(AgentOutline(reading: "<think>Name: no\nhm"), AgentOutline())
        XCTAssertEqual(AgentOutline(reading: "I can't help with that."), AgentOutline())
    }

    func testAChangeSendsWhatThereIs() {
        let question = AgentOutline.question("shorter answers", changing: AgentOutline(name: "Chef", instructions: "You suggest dinners from what is in the fridge."))
        XCTAssertTrue(question.contains("You suggest dinners from what is in the fridge."))
        XCTAssertTrue(question.contains("What to change: shorter answers"))
        XCTAssertFalse(AgentOutline.question("a chef", changing: AgentOutline()).contains("What to change"))
    }

    // MARK: Automations

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Sofia")!
        return calendar
    }

    /// Friday, December 25, 2026, 05:40.
    private var now: Date { day(2026, 12, 25).addingTimeInterval(5 * 3600 + 40 * 60) }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func wish(when: String) -> AutomationWish {
        AutomationWish(reading: "Name: Quiz\nTask: Quiz me on capitals.\nWhen: \(when)", now: now, calendar: calendar)
    }

    func testAnAutomationIsReadFromAReply() {
        let read = wish(when: "weekdays 08:00")
        XCTAssertEqual(read.name, "Quiz")
        XCTAssertEqual(read.task, "Quiz me on capitals.")
        XCTAssertEqual(read.frequency, .weekdays)
        XCTAssertEqual(read.hour, 8)
        XCTAssertEqual(read.minute, 0)
    }

    func testHowOften() {
        XCTAssertEqual(wish(when: "daily 07:30").frequency, .daily)
        XCTAssertEqual(wish(when: "daily 07:30").minute, 30)

        let weekly = wish(when: "weekly Monday, Thursday 19:00")
        XCTAssertEqual(weekly.frequency, .weekly)
        XCTAssertEqual(weekly.weekdays, [2, 5])
        XCTAssertEqual(weekly.hour, 19)
        XCTAssertEqual(wish(when: "weekly Monday, Tuesday, Wednesday, Thursday, Friday").frequency, .weekdays)

        let monthly = wish(when: "monthly 15 09:00")
        XCTAssertEqual(monthly.frequency, .monthly)
        XCTAssertEqual(monthly.dayOfMonth, 15)
        XCTAssertEqual(monthly.hour, 9)
        XCTAssertEqual(wish(when: "monthly last").dayOfMonth, 31)
        XCTAssertNil(wish(when: "monthly last").hour)
        XCTAssertNil(wish(when: "monthly 09:00").dayOfMonth, "The hour isn't the day")
    }

    func testASingleDay() {
        XCTAssertEqual(wish(when: "once today 21:00").date, day(2026, 12, 25))
        XCTAssertEqual(wish(when: "once tomorrow 18:30").date, day(2026, 12, 26))
        XCTAssertEqual(wish(when: "once Monday 10:00").date, day(2026, 12, 28))
        XCTAssertEqual(wish(when: "once Friday 19:00").date, day(2027, 1, 1), "Next Friday isn't today")
        XCTAssertEqual(wish(when: "once 2027-02-14 10:00").date, day(2027, 2, 14))
        XCTAssertEqual(wish(when: "once 2026-01-03 08:00").date, day(2027, 1, 3), "January, said in December, is the next one")
        XCTAssertEqual(wish(when: "Friday 2026-12-25 21:00").frequency, .once)
    }

    func testOneForNewFiles() {
        let any = wish(when: "file in Downloads")
        XCTAssertTrue(any.isForFiles)
        XCTAssertEqual(any.folder, "Downloads")
        XCTAssertEqual(any.fileNames, "")
        let some = wish(when: "File in My Bills named .pdf")
        XCTAssertEqual(some.folder, "My Bills")
        XCTAssertEqual(some.fileNames, ".pdf")
        XCTAssertNil(some.frequency)
        XCTAssertFalse(wish(when: "daily 08:00").isForFiles)
    }

    func testWhatIsNotSaidStaysOpen() {
        XCTAssertNil(wish(when: "none").frequency)
        XCTAssertNil(wish(when: "none").hour)
        XCTAssertNil(wish(when: "weekly 01").frequency)
        XCTAssertEqual(AutomationWish(reading: "Sorry, what?"), AutomationWish())
    }

    func testTheModelIsToldTheDay() {
        XCTAssertTrue(AutomationWish.question("every day a quiz", now: now, calendar: calendar).hasPrefix("Today is Friday 2026-12-25."))
    }
}
