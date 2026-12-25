import XCTest
@testable import LocalMind

final class PaletteSearchTests: XCTestCase {
    private func item(_ title: String, _ kind: PaletteItem.Kind = .chat, words: String = "") -> PaletteItem {
        PaletteItem(id: "\(kind).\(title)", kind: kind, title: title, words: words)
    }

    private func titles(_ query: String, _ items: [PaletteItem]) -> [String] {
        PaletteSearch.results(for: query, in: items).map(\.title)
    }

    func testTheClosestTitleLeads() {
        let items = [item("Rename the photos"), item("Photo trip"), item("My photo album"), item("Telephoto lens")]
        XCTAssertEqual(titles("photo", items), ["Photo trip", "Rename the photos", "My photo album", "Telephoto lens"])
    }

    func testASumIsWorkedOutAsItsTyped() {
        for (typed, answer) in [("1240*0.2", "248"), ("15% of 80", "12"), ("5 miles in km", "8.0467 km")] {
            let result = PaletteSearch.workedOut(typed)
            XCTAssertEqual(result.map(PaletteSearch.answer), answer, "\(typed): \(result ?? "nothing")")
        }
        let off = PaletteSearch.workedOut("20% off 50")
        XCTAssertEqual(off.map(PaletteSearch.answer), off, "both figures are kept")
        XCTAssertNotNil(PaletteSearch.workedOut("what time is it in Tokyo"))
        for typed in ["budget", "2026", "report 12", "gpt-4"] { XCTAssertNil(PaletteSearch.workedOut(typed), typed) }
    }

    func testEveryWordHasToBeFoundInAnyOrder() {
        let items = [item("Python Sorting Help"), item("Python basics")]
        XCTAssertEqual(titles("sort pyth", items), ["Python Sorting Help"])
        XCTAssertEqual(titles("sort ruby", items), [])
    }

    func testAccentsAndCapitalsDoNotMatter() {
        XCTAssertEqual(titles("cafe", [item("Café plans")]), ["Café plans"])
        XCTAssertEqual(titles("ВИЕНА", [item("Уикенд във Виена")]), ["Уикенд във Виена"])
        XCTAssertEqual(titles("東京", [item("来週の東京旅行")]), ["来週の東京旅行"])
    }

    func testACommandIsFoundByOtherWordsForIt() {
        let items = [item("Switch to Dark", .command, words: "theme appearance night"), item("Themes in Hamlet")]
        XCTAssertEqual(titles("theme", items), ["Themes in Hamlet", "Switch to Dark"])
        XCTAssertEqual(titles("night", items), ["Switch to Dark"])
    }

    func testEqualFindsKeepTheirOrderByKind() {
        let items = [item("Travel", .tool), item("Travel", .chat), item("Travel", .project)]
        XCTAssertEqual(PaletteSearch.results(for: "travel", in: items).map(\.kind), [.chat, .project, .tool])
    }

    func testNothingTypedFindsNothing() {
        XCTAssertEqual(titles("  ", [item("Anything")]), [])
    }

    func testASingleLetterOnlyBeginsWords() {
        XCTAssertEqual(titles("b", [item("Rabbit"), item("Big plans")]), ["Big plans"])
    }

    func testASingleCharacterThatIsAWordIsFoundAnywhere() {
        XCTAssertEqual(titles("京", [item("東京旅行")]), ["東京旅行"])
        XCTAssertEqual(titles("행", [item("서울 여행")]), ["서울 여행"])
    }

    /// A word of two letters is in nearly every chat; one of two characters
    /// is a whole word in Chinese or Japanese.
    func testWhichQueriesLookInsideChats() {
        XCTAssertFalse(PaletteSearch.looksInsideChats(for: "as"))
        XCTAssertTrue(PaletteSearch.looksInsideChats(for: "tea"))
        XCTAssertTrue(PaletteSearch.looksInsideChats(for: "東京"))
        XCTAssertTrue(PaletteSearch.looksInsideChats(for: "여행"))
    }

    func testAnApostropheIsFoundHoweverItIsWritten() {
        XCTAssertEqual(titles("shakespeare's", [item("Shakespeare’s Sonnets")]), ["Shakespeare’s Sonnets"])
        XCTAssertEqual(titles("l’été", [item("Plans pour l'été")]), ["Plans pour l'été"])
    }
}
