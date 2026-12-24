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

    func testControlTabWrapsRoundTheTabs() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(ChatTabBar.tab(after: a, in: [a, b, c], step: 1), b)
        XCTAssertEqual(ChatTabBar.tab(after: c, in: [a, b, c], step: 1), a)
        XCTAssertEqual(ChatTabBar.tab(after: a, in: [a, b, c], step: -1), c)
        XCTAssertNil(ChatTabBar.tab(after: a, in: [a], step: 1), "one tab: nowhere to go")
        XCTAssertEqual(ChatTabBar.tab(after: nil, in: [a, b], step: 1), a)
        XCTAssertEqual(ChatTabBar.tab(after: c, in: [a], step: 1), a, "from a new chat to the only other one")
        XCTAssertEqual(ChatTabBar.tab(after: c, in: [a, b], step: -1), b)
        XCTAssertNil(ChatTabBar.tab(after: a, in: [], step: 1))
    }

    func testDroppingATabMovesItIntoThePlaceItLandsOn() {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        let ids = [a, b, c, d]
        XCTAssertEqual(ChatTabBar.moving(a, onto: c, in: ids), [b, c, a, d], "from the left: after the target")
        XCTAssertEqual(ChatTabBar.moving(d, onto: b, in: ids), [a, d, b, c], "from the right: before it")
        XCTAssertEqual(ChatTabBar.moving(b, onto: b, in: ids), ids)
        let fromSidebar = UUID()
        XCTAssertEqual(ChatTabBar.moving(fromSidebar, onto: c, in: ids), [a, b, fromSidebar, c, d], "a chat not open goes in before the target")
        XCTAssertEqual(ChatTabBar.moving(a, onto: UUID(), in: ids), ids, "no target, no move")
    }

    func testCommandNumberPicksATabByPlaceAndNineTheLast() {
        let ids = (0..<4).map { _ in UUID() }
        XCTAssertEqual(ChatTabBar.tab(number: 1, in: ids), ids[0])
        XCTAssertEqual(ChatTabBar.tab(number: 4, in: ids), ids[3])
        XCTAssertNil(ChatTabBar.tab(number: 5, in: ids), "no fifth tab")
        XCTAssertEqual(ChatTabBar.tab(number: 9, in: ids), ids[3], "⌘9 is the last tab")
        XCTAssertNil(ChatTabBar.tab(number: 0, in: ids))
        XCTAssertNil(ChatTabBar.tab(number: 9, in: []))
    }

    func testArrowsMoveAmongSearchResults() {
        let a = UUID(), b = UUID(), c = UUID()
        func step(_ id: UUID?, _ step: Int) -> UUID? { SearchResultKeys.result(from: id, in: [a, b, c], step: step) }
        XCTAssertEqual(step(nil, 1), b, "Return opens the first, so ↓ goes to the second")
        XCTAssertEqual(step(nil, -1), a)
        XCTAssertEqual(step(b, 1), c)
        XCTAssertEqual(step(c, 1), c, "it stops at the end")
        XCTAssertEqual(step(UUID(), 1), b, "one that no longer matches")
        XCTAssertNil(SearchResultKeys.result(from: a, in: [], step: 1))
    }

    func testDeletingTheOpenChatShowsTheTabBesideIt() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let ids = [a, b, c, d]
        XCTAssertEqual(ChatTabBar.neighbour(of: b, in: ids, among: [a, c, d]), c, "not the last one")
        XCTAssertEqual(ChatTabBar.neighbour(of: d, in: ids, among: [a, b, c]), c)
        XCTAssertEqual(ChatTabBar.neighbour(of: b, in: ids, among: [a]), a, "several deleted")
        XCTAssertNil(ChatTabBar.neighbour(of: a, in: ids, among: []))
        XCTAssertNil(ChatTabBar.neighbour(of: UUID(), in: ids, among: ids))
    }
}
