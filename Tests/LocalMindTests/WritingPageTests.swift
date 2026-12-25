import XCTest
@testable import LocalMind

final class WritingPageTests: XCTestCase {
    func testChangesAreTakenBackAndPutBack() {
        var page = WritingPage(text: "One")
        page.replace(with: "Two")
        page.replace(with: "Two")
        page.text = "Two, edited"
        page.replace(with: "Three")
        page.undo()
        XCTAssertEqual(page.text, "Two, edited")
        page.undo()
        XCTAssertEqual(page.text, "One")
        XCTAssertFalse(page.canUndo)
        page.undo()
        XCTAssertEqual(page.text, "One")
        page.redo()
        page.redo()
        XCTAssertEqual(page.text, "Three")
        XCTAssertFalse(page.canRedo)
        page.undo()
        page.replace(with: "Four")
        XCTAssertFalse(page.canRedo)
    }

    func testATaskIsTickedAndUnticked() {
        var page = WritingPage(text: "# List\n- [ ] Buy seeds\n  - [x] Tomato  \n- Buy seeds")
        page.tick("Buy seeds")
        page.tick("Tomato")
        XCTAssertEqual(page.text, "# List\n- [x] Buy seeds\n  - [ ] Tomato  \n- Buy seeds")
        page.tick("Buy seeds")
        page.tick("Nothing like it")
        XCTAssertEqual(page.text, "# List\n- [ ] Buy seeds\n  - [ ] Tomato  \n- Buy seeds")
    }

    func testOnlySoManyVersionsAreKept() {
        var page = WritingPage(text: "0")
        for number in 1...50 { page.replace(with: "\(number)") }
        XCTAssertEqual(page.earlier.count, WritingPage.mostEarlier)
        XCTAssertEqual(page.earlier.last, "49")
    }

    func testItsNameIsItsFirstLine() {
        XCTAssertEqual(WritingPage(text: "\n\n## A **bee** year\nText").title, "A **bee** year")
        XCTAssertEqual(WritingPage(text: "***\nDear Ana,").title, "Dear Ana,")
        XCTAssertEqual(WritingPage(text: "  ").title, "New Page")
        XCTAssertEqual(WritingPage(text: String(repeating: "a", count: 80)).title.count, 61)
    }

    func testWords() {
        XCTAssertEqual(WritingPage(text: "Three short words.").wordCount, 3)
        XCTAssertEqual(WritingPage(text: "").wordCount, 0)
    }

    func testAnEmptyPageIsWrittenNotChanged() {
        let wish = PageChange.asked("A thank-you note")
        XCTAssertEqual(wish.prompt(for: ""), "A thank-you note")
        XCTAssertFalse(wish.instructions(isEmpty: true).contains("<text>"))
        XCTAssertTrue(wish.prompt(for: "Hi").hasSuffix("<text>\nHi\n</text>"))
    }

    func testTheTaskThatsMeantIsTicked() {
        var page = WritingPage(text: "- [ ] Buy\n- [ ] Buy milk\n1. [ ] Call Ana")
        page.tick("Buy milk")
        page.tick("Call Ana")
        XCTAssertEqual(page.text, "- [ ] Buy\n- [x] Buy milk\n1. [x] Call Ana")
    }

    func testAListOrRuleFirst() {
        XCTAssertEqual(WritingPage(text: "- [ ] Buy milk\n- [ ] Bread").title, "Buy milk")
        XCTAssertEqual(WritingPage(text: "---\n- One").title, "One")
        XCTAssertEqual(WritingPage(text: "```\ncode\n```").title, "code")
    }

    func testGoingOnFollowsFromWhereItStopped() {
        func gone(_ text: String, _ new: String) -> String { PageChange.goOn.applied(text, with: new) }
        XCTAssertEqual(gone("- a\n- b\n", "- c"), "- a\n- b\n- c")
        XCTAssertEqual(gone("The cat sat on", "the mat."), "The cat sat on the mat.")
        XCTAssertEqual(gone("# Cats", "they sleep."), "# Cats\n\nthey sleep.")
        XCTAssertEqual(gone("It was May.", "It was May.\n\nThen June."), "It was May.\n\nThen June.")
    }

    func testALongPageGoesOnFromItsEnd() {
        let long = (1...300).map { "Line \($0) of the page." }.joined(separator: "\n")
        let end = PageChange.goOn.needed(of: long) { $0.count < 1_000 }
        XCTAssertLessThan(end.count, 1_000)
        XCTAssertTrue(long.hasSuffix(end))
        XCTAssertTrue(end.hasPrefix("Line "))
        XCTAssertEqual(PageChange.goOn.needed(of: "Short.") { _ in true }, "Short.")
        // To change it, all of it is needed.
        XCTAssertEqual(PageChange.shorter.needed(of: long) { _ in false }, long)
    }
}
