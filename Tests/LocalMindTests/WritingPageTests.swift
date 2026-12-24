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
}
