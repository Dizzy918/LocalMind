//
//  MessageTextSizeTests.swift
//  LocalMindTests
//
//  View → Bigger Text and Smaller Text step through a fixed set of sizes,
//  and every font in a message grows with the body text.
//

import XCTest
@testable import LocalMind

final class MessageTextSizeTests: XCTestCase {

    func testBiggerAndSmallerStepThroughTheSizes() {
        XCTAssertEqual(MessageTextSize.bigger(than: 14), 15)
        XCTAssertEqual(MessageTextSize.bigger(than: 16), 18)
        XCTAssertEqual(MessageTextSize.smaller(than: 14), 13)
        XCTAssertEqual(MessageTextSize.smaller(than: 18), 16)
        XCTAssertEqual(MessageTextSize.bigger(than: 17), 18, "a size between steps goes to the next one up")
        XCTAssertEqual(MessageTextSize.smaller(than: 17), 16)
    }

    func testTheEndsStayPut() {
        XCTAssertEqual(MessageTextSize.bigger(than: MessageTextSize.largest), MessageTextSize.largest)
        XCTAssertEqual(MessageTextSize.smaller(than: MessageTextSize.smallest), MessageTextSize.smallest)
        XCTAssertEqual(MessageTextSize.clamped(100), MessageTextSize.largest)
        XCTAssertEqual(MessageTextSize.clamped(0), MessageTextSize.smallest)
        XCTAssertTrue(MessageTextSize.steps.contains(MessageTextSize.standard))
    }

    func testFontsGrowWithTheBodyText() {
        XCTAssertEqual(MessageTextSize.scaled(14, to: 14), 14)
        XCTAssertEqual(MessageTextSize.scaled(12, to: 14), 12, "code stays 12 points at the standard size")
        XCTAssertEqual(MessageTextSize.scaled(14, to: 18), 18)
        XCTAssertEqual(MessageTextSize.scaled(20, to: 21), 30)
        XCTAssertEqual(MessageTextSize.scaled(12, to: 18), 15.5, "rounded to half a point")
        XCTAssertEqual(MessageTextSize.scaled(14, to: 100), 24, "a stored size past the largest is held to it")
    }
}
