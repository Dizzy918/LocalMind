import XCTest
@testable import LocalMind

@MainActor
final class GoingOnTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("GoingOn-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testABookKeepsItsTextAndPlace() throws {
        let store = DataStore(baseDirectoryOverride: folder)
        var book = ReadingBook(title: "Garden", length: 10, words: 2)
        XCTAssertTrue(store.addReadingBook(book, text: "Rosen für dich"))
        book = try XCTUnwrap(store.readingBooksForActiveProfile.first)
        book.reached = 5
        book.recaps = [0: "A garden."]
        store.saveReadingBook(book)

        let reloaded = DataStore(baseDirectoryOverride: folder, defaults: store.defaults)
        let known = try XCTUnwrap(reloaded.readingBooks.first)
        XCTAssertEqual(known.reached, 5)
        XCTAssertEqual(known.recaps, [0: "A garden."])
        XCTAssertEqual(reloaded.readingText(of: known), "Rosen für dich")
        reloaded.deleteReadingBook(known)
        XCTAssertNil(reloaded.readingText(of: known))
        reloaded.saveReadingBook(known)
        XCTAssertTrue(reloaded.readingBooks.isEmpty, "a page turned in a book taken off the shelf doesn't put it back")
    }

    func testWhatsBegunIsOffered() {
        let store = DataStore(baseDirectoryOverride: folder)
        XCTAssertTrue(GoingOn.found(in: store).isEmpty)
        var book = ReadingBook(title: "Garden", length: 100, words: 20)
        XCTAssertTrue(store.addReadingBook(book, text: "x"))
        XCTAssertTrue(GoingOn.found(in: store).isEmpty, "not begun")
        book = store.readingBooks[0]
        book.reached = 40
        store.saveReadingBook(book)
        XCTAssertEqual(GoingOn.found(in: store).map(\.detail), ["40% read"])
        XCTAssertTrue(GoingOn.found(in: store, now: Date().addingTimeInterval(40 * 86_400)).isEmpty, "long forgotten")
        book.reached = 100
        store.saveReadingBook(book)
        store.saveNote(Note(page: WritingPage(text: "Seeds to buy")))
        XCTAssertEqual(GoingOn.found(in: store).map(\.title), ["Seeds to buy"])
    }

    func testTheNextStepOfAPlanIsOffered() {
        let store = DataStore(baseDirectoryOverride: folder)
        var plan = Plan(goal: "Move", steps: [.init(title: "Call Ana", days: 1), .init(title: "Pack", days: 20)])
        plan.schedule()
        store.savePlan(plan)
        XCTAssertEqual(GoingOn.found(in: store).map(\.title), ["Call Ana"])
        plan = store.plans[0]
        plan.setDone(true, step: plan.steps[0].id)
        store.savePlan(plan)
        XCTAssertTrue(GoingOn.found(in: store).isEmpty, "the next is weeks away")
        let reloaded = DataStore(baseDirectoryOverride: folder, defaults: store.defaults)
        XCTAssertEqual(reloaded.plans.first?.doneCount, 1)
        reloaded.deletePlan(plan)
        XCTAssertTrue(DataStore(baseDirectoryOverride: folder, defaults: store.defaults).plans.isEmpty)
    }

    func testParagraphsToSpeak() {
        let text = "One two.\nThree.\n" as NSString
        XCTAssertEqual(BookSpeaker.paragraph(at: 4, in: text), NSRange(location: 4, length: 5))
        XCTAssertEqual(BookSpeaker.paragraph(at: 9, in: text), NSRange(location: 9, length: 7))
        XCTAssertNil(BookSpeaker.paragraph(at: 16, in: text))
    }

    func testReadingAloudBeginsWithAWholeWord() {
        let text = "One two.\nThree.\n" as NSString
        XCTAssertEqual([0, 2, 4, 6, 9, 12, 16].map { BookSpeaker.wordStart(at: $0, in: text) }, [0, 0, 4, 4, 9, 9, 16])
        let long = String(repeating: "花", count: 100) as NSString
        XCTAssertEqual(BookSpeaker.wordStart(at: 70, in: long), 70)
    }
}
