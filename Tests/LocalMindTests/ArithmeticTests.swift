//
//  ArithmeticTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class ArithmeticTests: XCTestCase {
    func testPercentagesInOtherLanguages() {
        XCTAssertEqual(Arithmetic.results(in: "Колко е 15% от 80?"), ["15% of 80 = 12"])
        XCTAssertEqual(Arithmetic.results(in: "Was sind 19 Prozent von 1.249,99?"), ["19% of 1249.99 = 237.4981"])
        XCTAssertEqual(Arithmetic.results(in: "Combien font 15 % de 2 500 ?"), ["15% of 2500 = 375"])
        XCTAssertEqual(Arithmetic.results(in: "15% von 1.200"), [], "a thousand or little over one")
        XCTAssertEqual(Arithmetic.results(in: "15% of 2 500"), [], "it was taken for 15% of 2")
    }

    private func result(_ text: String) -> [String] { Arithmetic.results(in: text) }

    func testSumsAreWorkedOut() {
        XCTAssertEqual(result("What is 4,837 × 269?"), ["4837 * 269 = 1301153"])
        XCTAssertEqual(result("2+2"), ["2 + 2 = 4"])
        XCTAssertEqual(result("what's 1200-345.5"), ["1200 - 345.5 = 854.5"])
        XCTAssertEqual(result("Calculate (12 + 8) * 3^2 / 4 please"), ["(12 + 8) * 3 ^ 2 / 4 = 45"])
        XCTAssertEqual(result("I bought 3 x 19.99 and 2 x 4.50, what did I pay?"), ["3 * 19.99 = 59.97", "2 * 4.5 = 9"])
        XCTAssertEqual(result("Колко е 125 * 48?"), ["125 * 48 = 6000"])
        XCTAssertEqual(result("100 / 7 ="), ["100 / 7 ≈ 14.28571429"])
        XCTAssertEqual(result("what is 10 / 4"), ["10 / 4 = 2.5"])
        XCTAssertEqual(result("what is 2**64"), ["2 ^ 64 = 18446744073709551616"])
        XCTAssertEqual(result("what is -5 + 3 * -2"), [], "a sign in front may be a dash")
        XCTAssertEqual(result("what is 7 - 10"), ["7 - 10 = -3"])
        XCTAssertEqual(result("My list:\n- 3 x 19.99\n- 2x4"), ["3 * 19.99 = 59.97"])
        XCTAssertEqual(result("Find the product of 34X65"), ["34 * 65 = 2210"])
    }

    func testPercentages() {
        XCTAssertEqual(result("What is 17.5% of 2,340?"), ["17.5% of 2340 = 409.5"])
        XCTAssertEqual(result("a 20% tip on $86.40"), ["20% of 86.4 = 17.28, which added on makes 103.68"])
        XCTAssertEqual(result("The coat is 30% off €60."), ["30% of 60 = 18, which taken off leaves 42"])
        XCTAssertEqual(result("8 percent of 50"), ["8% of 50 = 4"])
        XCTAssertEqual(result("20% of 50% of people"), [])
    }

    /// "1.250 + 3.400" is 4.65 in English and 4650 in German.
    func testAThousandOrLittleOverOne() {
        XCTAssertEqual(result("What is 1.250 + 3.400?"), ["1.25 + 3.4 = 4.65"])
        XCTAssertEqual(result("Was ist 1.250 + 3.400?"), [])
        XCTAssertEqual(result("1.250 + 3.400"), [])
        XCTAssertEqual(result("Колко е 1,250 + 3,4?"), [])
        XCTAssertEqual(result("What is 1,250 + 3,4?"), [])
        XCTAssertEqual(result("0,001 * 60,985"), [])
        XCTAssertEqual(result("Was ist 1.249,99 + 50,01?"), ["1249.99 + 50.01 = 1300"])
    }

    func testDiscountsAndMillions() {
        XCTAssertEqual(result("A 20% discount on $50"), ["20% of 50 = 10, which taken off leaves 40"])
        XCTAssertEqual(result("What is 15% of $1.2 million?"), [])
        XCTAssertEqual(result("What is 3 + 4 million?"), [])
    }

    func testNumbersThatAreNoSumsAreLeftAlone() {
        for text in [
            "We're open 24/7", "Call me on +359 88 123 4567", "Meet me 10-12 on 2026-12-24", "It was 24/12/2026",
            "A 1920x1080 screen", "3/4 cup of flour", "Version 1.2.3 is out", "pages 10 - 12", "Is 2026-12-24 a Thursday",
            "what is 2026-12-24", "the 2020-2024 period", "a 5-3 win", "```\nx = 3 * 4\n```", "3 * 4kg",
            "what is 5 / 0", "what is 3 + + 4 )", "ISBN 978-0-13-468599-1", "192.168.1.1/24", "",
            "Solve 3x² + 7x - 4 = 0", "Solve x^2 + 2x - 15 = 0", "5x2 +2x -3 =0", "Simplify a - 3 + 4", "Simplify 3 + 4 * y",
            "My number is 555-123-4567", "The locker is 1/4 as big", "Seniors are 2/5 of the staff",
        ] {
            XCTAssertEqual(result(text), [], text)
        }
    }

    /// More digits than can be held exactly: no result, rather than one
    /// that's nearly right and called exact.
    func testAResultThatIsNotExactIsNotGiven() {
        XCTAssertEqual(result("what is 9^50"), [])
        XCTAssertEqual(result("what is 2^100000"), [])
    }

    func testTheNoteGoesWithTheQuestionOnly() throws {
        XCTAssertNil(Arithmetic.note(for: "Tell me a story"))
        let note = try XCTUnwrap(Arithmetic.note(for: "what is 12 * 12"))
        XCTAssertTrue(note.hasSuffix("12 * 12 = 144.)"), note)
        let withFile = ComposerAttachment.message(text: "Check this", attachments: [ComposerAttachment(name: "a.txt", fullText: "what is 3 * 4")])
        XCTAssertNil(Arithmetic.note(for: withFile), "a file's own sums aren't being asked")
    }

    func testAtMostAFewAreWorkedOut() {
        XCTAssertEqual(result((1...9).map { "\($0) * 3" }.joined(separator: ", then ")).count, Arithmetic.limit)
    }
}
