import XCTest
@testable import LocalMind

final class WholeReadingTests: XCTestCase {
    private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    func testNothingIsLeftOut() {
        let paragraphs = (1...80).map { "Clause \($0). The parties agree on matter \($0) in writing. It holds until they say otherwise." }
        let text = paragraphs.joined(separator: "\n\n")
        let parts = WholeReading.parts(of: text, tokens: 100, estimate: words)
        XCTAssertGreaterThan(parts.count, 10)
        XCTAssertEqual(parts.joined(), text)
        for part in parts { XCTAssertLessThanOrEqual(words(part), 100) }
        // Each begins with a paragraph.
        for part in parts { XCTAssertTrue(part.hasPrefix("Clause"), String(part.prefix(30))) }
    }

    func testAShortTextIsOnePart() {
        XCTAssertEqual(WholeReading.parts(of: "Just this.", tokens: 100, estimate: words), ["Just this."])
        XCTAssertEqual(WholeReading.parts(of: "", tokens: 100, estimate: words), [""])
    }

    func testATextWithoutBreaksIsStillRead() {
        let text = String(repeating: "あ", count: 5_000)
        let parts = WholeReading.parts(of: text, tokens: 900, estimate: \.count)
        XCTAssertEqual(parts.joined(), text)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 900 })
        XCTAssertLessThan(parts.count, 8)
    }

    func testADenserPartIsMadeShorter() {
        // Figures cost far more than their share of the text.
        let text = String(repeating: "plain words here. ", count: 300) + String(repeating: "9", count: 3_000)
        let cost: (String) -> Int = { text in text.reduce(0) { $0 + ($1.isNumber ? 4 : 1) } }
        let parts = WholeReading.parts(of: text, tokens: 1_000, estimate: cost)
        XCTAssertEqual(parts.joined(), text)
        XCTAssertTrue(parts.allSatisfy { cost($0) <= 1_000 }, "\(parts.map(cost))")
    }

    func testNotes() {
        XCTAssertNil(WholeReading.read("NOTHING"))
        XCTAssertNil(WholeReading.read("- Nothing.\n"))
        XCTAssertNil(WholeReading.read("<think>Is there anything?</think>\n"))
        XCTAssertEqual(WholeReading.read("- The rent is 900.\n"), "- The rent is 900.")
        XCTAssertEqual(WholeReading.joined(["a", nil, "c"]), "Part 1 of 3:\na\n\nPart 3 of 3:\nc")
        XCTAssertEqual(WholeReading.joined(["a"]), "a")
        XCTAssertEqual(WholeReading.joined([nil]), "")
    }

    func testTheQuestionComesLast() {
        let message = WholeReading.question("What's the rent?", notes: "- 900", on: ["Lease.pdf"])
        XCTAssertTrue(message.hasSuffix("What's the rent?"))
        XCTAssertTrue(message.contains("all of Lease.pdf"))
        XCTAssertTrue(message.contains("- 900"))
    }

    func testPartSizes() {
        XCTAssertEqual(WholeReading.partCount(tokens: 25_000, window: 4_096), 12)
        XCTAssertEqual(WholeReading.partCount(tokens: 100, window: 4_096), 1)
        XCTAssertEqual(WholeReading.partTokens(window: 131_072), 6_000)
    }
}
