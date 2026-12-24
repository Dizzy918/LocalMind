//
//  WorldClockTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class WorldClockTests: XCTestCase {
    func testOtherLanguages() throws {
        let sofia = try XCTUnwrap(TimeZone(identifier: "Europe/Sofia"))
        let noon = Date(timeIntervalSince1970: 1_798_113_600)
        for question in ["Колко е часът в Токио?", "Wie spät ist es in Tokio?", "Quelle heure est-il à Tokyo ?", "Который час в Токио?", "¿Qué hora es en Japón?"] {
            let said = WorldClock.results(in: question, now: noon, here: sofia)
            XCTAssertEqual(said.count, 2, question)
            XCTAssertTrue(said.last?.contains("21:00") == true, "\(question): \(said)")
        }
        XCTAssertTrue(WorldClock.results(in: "Который час в Москве?", now: noon, here: sofia).last?.hasSuffix("in Moscow") == true)
        for (first, then) in [("What time is it in Tokyo?", "And in London?"), ("Колко е часът в Токио?", "А в Лондон?"), ("Wie spät ist es in Tokio?", "Und in London?")] {
            XCTAssertTrue(WorldClock.results(in: then, after: [first], now: noon, here: sofia).last?.contains("12:00") == true, then)
            XCTAssertEqual(WorldClock.results(in: then, after: [first, then], now: noon, here: sofia).count, 2, then)
            XCTAssertEqual(WorldClock.results(in: then, after: ["Tell me about Tokyo"], now: noon, here: sofia), [], then)
            XCTAssertEqual(WorldClock.results(in: "OK!", after: [first], now: noon, here: sofia), [])
        }
        XCTAssertEqual(WorldClock.results(in: "Колко е часът?", now: noon, here: sofia).count, 1)
        for question in ["Колко е часът в Нарния?", "Сколько времени осталось в игре, когда Денвер довел счет до 24-10?", "Es ist spät in Tokio"] {
            XCTAssertEqual(WorldClock.results(in: question, now: noon, here: sofia), [], question)
        }
    }

    /// 05:05 UTC on Thursday, 24 December 2026.
    private func result(_ text: String) -> [String] {
        WorldClock.results(in: text, now: Date(timeIntervalSince1970: 1_798_088_700), here: TimeZone(identifier: "Europe/Sofia")!)
    }

    private let here = "It is now 07:05 on Thursday, 24 December (UTC+2) where I am"

    func testTheTimeHereAndElsewhere() {
        XCTAssertEqual(result("What time is it?"), [here])
        XCTAssertEqual(result("what's the time"), [here])
        XCTAssertEqual(result("What time is it in Tokyo?"), [here, "14:05 on Thursday, 24 December (UTC+9) in Tokyo"])
        XCTAssertEqual(result("What's the time difference between new york and Mumbai?"), [
            here, "00:05 on Thursday, 24 December (UTC-5) in New York", "10:35 on Thursday, 24 December (UTC+5:30) in Mumbai",
        ])
        XCTAssertEqual(result("If it's 3pm in the UK, what is it in San Francisco?"), [
            here, "05:05 on Thursday, 24 December (UTC+0) in UK", "21:05 on Wednesday, 23 December (UTC-8) in San Francisco",
        ])
    }

    func testPlacesAreWrittenAsTheirNames() {
        XCTAssertEqual(result("What is the time in Oslo, and 5 pm EST?").dropFirst().map { $0.components(separatedBy: " in ").last }, ["Oslo", "EST"])
    }

    func testOtherTalkOfTimeIsLeftAlone() {
        for text in [
            "What is the best time to visit Tokyo?", "What time should I wake up?", "Tell me about Paris", "What time does a bakery open?",
            "Write a story about a time in the war", "Meet at 3 pm", "",
        ] {
            XCTAssertEqual(result(text), [], text)
        }
    }

    func testTheTimeGoesWithTheQuestion() {
        XCTAssertEqual(Arithmetic.note(for: "What time is it?")?.contains("From this Mac's clock: It is now "), true)
        XCTAssertEqual(Arithmetic.note(for: "What time is it? And what is 2+2?")?.contains("calculator"), true)
    }
}
