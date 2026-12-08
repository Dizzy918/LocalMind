//
//  TabPickerTests.swift
//  LocalMindTests
//
//  The ⌘T picker finds a chat by the words of its title.
//

import XCTest
@testable import LocalMind

final class TabPickerTests: XCTestCase {

    func testEveryWordMustAppearInAnyOrder() {
        XCTAssertTrue(TabPickerView.title("Python Sorting Algorithm Help", matches: "sort python"))
        XCTAssertFalse(TabPickerView.title("Python Sorting Algorithm Help", matches: "sort rust"))
    }

    func testIgnoresCaseAndAccents() {
        XCTAssertTrue(TabPickerView.title("Café plans for Friday", matches: "CAFE"))
        XCTAssertTrue(TabPickerView.title("Resume review", matches: "résumé"))
    }

    func testAnEmptyQueryMatchesEverything() {
        XCTAssertTrue(TabPickerView.title("Anything", matches: ""))
        XCTAssertTrue(TabPickerView.title("Anything", matches: "   "))
    }
}
