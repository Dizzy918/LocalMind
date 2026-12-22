//
//  DictatedTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class DictatedTextTests: XCTestCase {

    /// Feeds results in, each a number of seconds after the one before.
    private func dictated(_ results: [(after: TimeInterval, text: String)]) -> String {
        var dictation = DictatedText()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        for result in results {
            now += result.after
            dictation.update(result.text, at: now)
        }
        return dictation.text
    }

    func testWhatWasSaidBeforeAPauseIsKept() {
        XCTAssertEqual(dictated([
            (0, "Remind me"), (0.3, "Remind me to call"), (0.3, "Remind me to call Anna."),
            (1.5, "And"), (0.2, "And buy"), (0.2, "And buy milk."),
            (2, "Then"), (0.3, "Then rest.")
        ]), "Remind me to call Anna. And buy milk. Then rest.")
    }

    func testAResultThatCarriesOnReplacesTheOneBefore() {
        XCTAssertEqual(dictated([(0, "Hello"), (2, "Hello there"), (2, "Hello, there how are you")]),
                       "Hello, there how are you")
        XCTAssertEqual(dictated([(0, "Hello there"), (2, "Hello there.")]), "Hello there.")
    }

    func testAChangeOfMindIsntAPause() {
        XCTAssertEqual(dictated([(0, "I scream"), (0.2, "Ice"), (0.2, "Ice cream")]), "Ice cream")
    }

    func testABlankLastResultLosesNothing() {
        XCTAssertEqual(dictated([(0, "Good morning"), (3, "")]), "Good morning")
    }

    func testTheWholeTextComingBackIsntDoubled() {
        XCTAssertEqual(dictated([(0, "Good morning"), (2, "Anna"), (1, "Good morning Anna")]), "Good morning Anna")
    }
}
