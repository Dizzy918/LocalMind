import XCTest
@testable import LocalMind

final class NoteTests: XCTestCase {
    func testTheListShowsItsFirstLines() {
        let note = Note(page: WritingPage(text: "# **Garden** plan\n\n- [ ] Buy seeds\nMore"))
        XCTAssertEqual(note.title, "Garden plan")
        XCTAssertEqual(note.snippet, "Buy seeds")
        XCTAssertEqual(Note(page: WritingPage(text: "")).title, "New Note")
        XCTAssertEqual(Note(page: WritingPage(text: "One line")).snippet, "")
        let table = Note(page: WritingPage(text: "| Year | Costs |\n|---|--:|\n| 2020 | 4 |"))
        XCTAssertEqual(table.title, "Year, Costs")
        XCTAssertEqual(table.snippet, "2020, 4")
        XCTAssertEqual(Note(page: WritingPage(text: "Figures\n\n| Year | Costs |\n|---|--:|\n| 2020 | 4 |")).snippet, "Year, Costs")
    }

    func testItsAddressLeadsBackToIt() {
        let note = Note(page: WritingPage(text: "a"))
        XCTAssertEqual(Note.id(from: note.address), note.id)
        XCTAssertNil(Note.id(from: "https://example.com/note?id=\(note.id)"))
        XCTAssertNil(Note.id(from: "localmind://open?id=\(note.id)"))
    }

    func testFindingAndSorting() {
        func note(_ text: String, _ age: Double, pinned: Bool = false) -> Note {
            Note(page: WritingPage(text: text), isPinned: pinned, updatedAt: Date(timeIntervalSince1970: -age))
        }
        let notes = [note("Old café visit", 9), note("New idea", 1), note("Pinned", 5, pinned: true)]
        XCTAssertEqual(Note.shown(notes, search: "").map(\.title), ["Pinned", "New idea", "Old café visit"])
        XCTAssertEqual(Note.shown(notes, search: "visit cafe").map(\.title), ["Old café visit"])
        XCTAssertEqual(Note.shown(notes, search: "cafe tea").count, 0)
    }

    func testANoteNeverTakesAFilesPlaceAmongTheDocuments() {
        let file = KnowledgeDocument(id: UUID(), name: "Recipes", addedAt: Date(), chunkCount: 1)
        let address = Note.address(of: UUID())
        XCTAssertFalse(KnowledgeBaseStore.isSameDocument(file, name: "Recipes", sourcePath: nil, webAddress: address))
        var kept = file
        kept.webAddress = address
        XCTAssertTrue(KnowledgeBaseStore.isSameDocument(kept, name: "New name", sourcePath: nil, webAddress: address))
        XCTAssertFalse(KnowledgeBaseStore.isSameDocument(kept, name: "Recipes", sourcePath: nil, webAddress: nil))
        XCTAssertNotNil(kept.noteID)
        XCTAssertNil(file.noteID)
    }

    func testGoingOnAsksForWhatComesNextOnly() {
        XCTAssertTrue(PageChange.goOn.instructions(isEmpty: false).contains("only what comes next"))
        XCTAssertEqual(PageChange.goOn.applied("It began in May.\n", with: "Then came June."), "It began in May.\n\nThen came June.")
        XCTAssertEqual(PageChange.shorter.applied("Long", with: "Short"), "Short")
    }
}
