//
//  DateSumsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class DateSumsTests: XCTestCase {
    func testOtherLanguages() {
        // Thursday, 24 December 2026.
        let today = Date(timeIntervalSince1970: 1_798_113_600)
        func result(_ question: String) -> String { DateSums.results(in: question, today: today, timeZone: .gmt).joined() }
        for question in ["Колко дни има до 5 юни?", "Wie viele Tage sind es bis zum 5. Juni?", "Combien de jours jusqu'au 5 juin ?", "Сколько дней до 5 июня?", "Ile dni do 5 czerwca?"] {
            XCTAssertTrue(result(question).hasPrefix("From today to Saturday, 5 June 2027 is 163 days"), "\(question): \(result(question))")
        }
        XCTAssertTrue(result("Колко дни минаха от 5 март?").hasPrefix("From Thursday, 5 March 2026 to today is 294 days"))
        XCTAssertEqual(result("Какъв ден е 14 март 2027?"), "That day is a Sunday, 14 March 2027")
        XCTAssertEqual(result("Quel jour est le 14.07.2027 ?"), "That day is a Wednesday, 14 July 2027")
        XCTAssertEqual(result("Коя дата е след 90 дни?"), "90 days from today is Wednesday, 24 March 2027")
        XCTAssertEqual(result("Срещата е на 5 юни"), "")
        for (first, then) in [("How many days until 5 June?", "And until New Year's Eve?"), ("How many days until 5 June?", "And 31 December?"), ("Колко дни има до 5 юни?", "А до 31 декември?")] {
            XCTAssertEqual(DateSums.results(in: then, after: [first], today: today, timeZone: .gmt), ["From today to Thursday, 31 December 2026 is 7 days"], then)
            XCTAssertEqual(DateSums.results(in: then, after: ["Tell me about June"], today: today, timeZone: .gmt), [], then)
        }
    }

    /// Thursday, 24 December 2026, late in the evening in Sofia.
    private func result(_ text: String) -> [String] {
        let zone = TimeZone(identifier: "Europe/Sofia")!
        return DateSums.results(in: text, today: Date(timeIntervalSince1970: 1_798_146_000), timeZone: zone)
    }

    func testDaysUntilADate() {
        XCTAssertEqual(result("How many days until 5 June?"),
                       ["From today to Saturday, 5 June 2027 is 163 days, which is 23 weeks and 2 days, or 5 months, 12 days"])
        XCTAssertEqual(result("how many days until New Year's Eve"), ["From today to Thursday, 31 December 2026 is 7 days"])
        XCTAssertEqual(result("How long until Christmas?"), ["From today to Friday, 25 December 2026 is 1 day"])
        XCTAssertEqual(result("how many days till Feb 29"), [
            "From today to Tuesday, 29 February 2028 is 432 days, which is 61 weeks and 5 days, or 1 year, 2 months, 5 days"
        ])
    }

    func testDaysSinceAndBetween() {
        XCTAssertEqual(result("How many days since December 1st?"),
                       ["From Tuesday, 1 December 2026 to today is 23 days, which is 3 weeks and 2 days"])
        XCTAssertEqual(result("How many days are there between 2026-03-01 and March 15, 2026?"),
                       ["From Sunday, 1 March 2026 to Sunday, 15 March 2026 is 14 days, which is 2 weeks"])
    }

    func testTheDayOfTheWeek() {
        XCTAssertEqual(result("What day of the week is 14 March 2027?"), ["That day is a Sunday, 14 March 2027"])
        XCTAssertEqual(result("what day was July 20, 1969"), ["That day is a Sunday, 20 July 1969"])
    }

    func testMoreWaysToAsk() {
        XCTAssertEqual(result("Is 1 May 2027 a Saturday?"), ["That day is a Saturday, 1 May 2027"])
        XCTAssertEqual(result("how many weeks to 21st of January 2027"), ["From today to Thursday, 21 January 2027 is 28 days, which is 4 weeks"])
        XCTAssertEqual(result("days between March 15, 2026 and 2026-03-01"), ["From Sunday, 1 March 2026 to Sunday, 15 March 2026 is 14 days, which is 2 weeks"])
    }

    func testTheDateAfterSomeTime() {
        XCTAssertEqual(result("What's the date in 90 days?"), ["90 days from today is Wednesday, 24 March 2027"])
        XCTAssertEqual(result("what day was 100 days ago?"), ["100 days before today is Tuesday, 15 September 2026"])
        XCTAssertEqual(result("What will the date be in 6 weeks"), ["6 weeks from today is Thursday, 4 February 2027"])
    }

    func testOtherTalkOfDatesIsLeftAlone() {
        for text in [
            "Plan 3 days in Kyoto from 5 June", "I was born on 5 June 1990", "How many days are in 31 June 2027?",
            "It may 5 days take", "Write a post for 24/12/2026", "How many days does it take to learn Swift?",
            "What day is it?", "How long is the Nile", "What can I cook in 30 minutes?", "",
        ] {
            XCTAssertEqual(result(text), [], text)
        }
    }

    /// Each day was the next there is: from 1 January to 31 December was
    /// "1 day" in the last week of the year.
    func testFromOneDayToAnother() {
        let today = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)) ?? Date()
        func first(_ question: String) -> String { DateSums.results(in: question, today: today).first ?? "" }
        XCTAssertTrue(first("How many days from 1 January to 31 December?").contains(" is 364 days"))
        XCTAssertTrue(first("How many days are there between 20 December and 5 January?").contains(" is 16 days"))
        XCTAssertTrue(first("Колко дни има между 20 декември и 5 януари?").contains(" is 16 days"))
        XCTAssertTrue(first("Combien de jours du 1 janvier au 5 juin ?").contains(" is 155 days"))
        XCTAssertTrue(first("How many days to Christmas from 5 November?").contains(" is 50 days"))
        // The first day was left out, and it was counted from today.
        for question in ["How many days between 1 and 15 March?", "How many days from March 1 to 15?", "Wie viele Tage vom 1. bis 15. März?", "Колко дни от 1 до 15 март?"] {
            XCTAssertEqual(first(question), "From Monday, 1 March 2027 to Monday, 15 March 2027 is 14 days, which is 2 weeks", question)
        }
    }

    /// Holidays aren't known, and Monday isn't today.
    func testDaysThatCannotBeCounted() {
        for question in ["How many working days until 5 June?", "How many days from Monday to 5 June?", "Колко работни дни до 5 юни?", "Wie viele Arbeitstage bis zum 5. Juni?"] {
            XCTAssertEqual(DateSums.results(in: question), [], question)
        }
    }

    func testSoLongBeforeOrAfterADay() {
        XCTAssertEqual(DateSums.results(in: "What's the date 100 days after 5 March 2027?"), ["100 days after Friday, 5 March 2027 is Sunday, 13 June 2027"])
        XCTAssertEqual(DateSums.results(in: "What date is 6 weeks before 31 March 2027?"), ["6 weeks before Wednesday, 31 March 2027 is Wednesday, 17 February 2027"])
    }
}
