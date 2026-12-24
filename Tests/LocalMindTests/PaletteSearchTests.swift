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

    func testAnApostropheIsFoundHoweverItIsWritten() {
        XCTAssertEqual(titles("shakespeare's", [item("Shakespeare’s Sonnets")]), ["Shakespeare’s Sonnets"])
        XCTAssertEqual(titles("l’été", [item("Plans pour l'été")]), ["Plans pour l'été"])
    }
}
