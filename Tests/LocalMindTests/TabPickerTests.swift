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

    func testClosingOtherTabsAndTabsToTheRight() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(ChatTabBar.tabs(besides: b, in: [a, b, c], rightOnly: false), [a, c])
        XCTAssertEqual(ChatTabBar.tabs(besides: b, in: [a, b, c], rightOnly: true), [c])
        XCTAssertEqual(ChatTabBar.tabs(besides: c, in: [a, b, c], rightOnly: true), [])
        XCTAssertEqual(ChatTabBar.tabs(besides: UUID(), in: [a, b], rightOnly: false), [], "a tab that's gone closes nothing")
    }
}
