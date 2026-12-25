import XCTest
@testable import LocalMind

final class BookFindTests: XCTestCase {
    private let text = "One\nThe café wasn’t open.\nTwo\nShe said “no” at the CAFE, and the old waiter who had known her for years only shrugged at the cafe."

    private func found(_ term: String) -> [BookFind.Match] {
        BookFind.matches(of: term, in: text, chapterStarts: [0, (text as NSString).range(of: "Two").location])
    }

    func testEveryPlaceIsFoundWithItsChapter() {
        let cafes = found("cafe")
        XCTAssertEqual(cafes.map(\.words), ["café", "CAFE", "cafe"])
        XCTAssertEqual(cafes.map(\.chapter), [0, 1, 1])
        XCTAssertEqual(cafes.map { (text as NSString).substring(with: $0.range) }, ["café", "CAFE", "cafe"])
        XCTAssertEqual(found("café").count, 1)
        XCTAssertTrue(found("  ").isEmpty)
        XCTAssertTrue(found("tea").isEmpty)
    }

    func testQuotesAsTheyAreTyped() {
        XCTAssertEqual(found("wasn't").map(\.words), ["wasn’t"])
        XCTAssertEqual(found("\"no\"").map(\.words), ["“no”"])
    }

    func testTheLineAroundItIsShown() {
        let cafes = found("cafe")
        XCTAssertEqual(cafes[0].before, "The ")
        XCTAssertEqual(cafes[0].after.trimmingCharacters(in: .whitespaces), "wasn’t open.")
        XCTAssertTrue(cafes[2].before.hasPrefix("…"))
        XCTAssertTrue(cafes[2].before.hasSuffix(" shrugged at the "))
        XCTAssertEqual(cafes[2].after, ".")
        // Neither end cuts an emoji in two.
        let emoji = String(repeating: "👩‍👩‍👧", count: 60)
        let match = BookFind.matches(of: "x", in: emoji + "x" + emoji, chapterStarts: [0]).first
        XCTAssertEqual(match?.before.contains("\u{FFFD}"), false)
        XCTAssertEqual(match?.after.contains("\u{FFFD}"), false)
    }

    func testTheNextOneComesFirst() {
        let cafes = found("cafe")
        XCTAssertEqual(BookFind.first(in: cafes, from: 0), 0)
        XCTAssertEqual(BookFind.first(in: cafes, from: cafes[1].range.location), 1)
        XCTAssertEqual(BookFind.first(in: cafes, from: text.utf16.count), 0)
        XCTAssertNil(BookFind.first(in: [], from: 0))
    }

    func testAnEverydayWordIsFoundOnlySoManyTimes() {
        XCTAssertEqual(BookFind.matches(of: "a", in: String(repeating: "a ", count: 2_000), chapterStarts: [0]).count, BookFind.most)
    }
}
