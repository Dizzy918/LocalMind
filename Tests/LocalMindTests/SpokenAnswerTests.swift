//
//  SpokenAnswerTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class SpokenAnswerTests: XCTestCase {

    /// Feeds `text` in a few characters at a time, as a model writes it.
    private func pieces(_ text: String, by step: Int = 1) -> [String] {
        var answer = SpokenAnswer()
        var found: [String] = []
        var end = text.startIndex
        while end < text.endIndex {
            end = text.index(end, offsetBy: step, limitedBy: text.endIndex) ?? text.endIndex
            if let piece = answer.next(in: String(text[..<end]), isWhole: false) { found.append(piece) }
        }
        if let piece = answer.next(in: text, isWhole: true) { found.append(piece) }
        return found.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func testSentencesAreReadAsTheyAreFinished() {
        XCTAssertEqual(pieces("Paris is the capital. It has two million people! Why ask?"),
                       ["Paris is the capital.", "It has two million people!", "Why ask?"])
        XCTAssertEqual(pieces("東京は首都です。人口は多いです。"), ["東京は首都です。", "人口は多いです。"])
    }

    func testASentenceIsNotCutAtAnAbbreviationOrANumber() {
        XCTAssertEqual(pieces("Ask Dr. Smith, e.g. about 3.5 mg. Then J. Doe."), ["Ask Dr. Smith, e.g. about 3.5 mg.", "Then J. Doe."])
        XCTAssertEqual(pieces("1. Boil water. Add salt.\n2. Wait."), ["1. Boil water.", "Add salt.", "2. Wait."])
        XCTAssertEqual(pieces("See No. 5 there. He said no. Then left."), ["See No. 5 there.", "He said no.", "Then left."])
        XCTAssertEqual(pieces("It was 1990. Then came more."), ["It was 1990.", "Then came more."])
    }

    func testEmphasisLinksAndCodeStayWhole() {
        XCTAssertEqual(pieces("**Yes. Really.** See [Dr. No. It works](https://a.b/c). `a. B` is code."),
                       ["**Yes. Really.**", "See [Dr. No. It works](https://a.b/c).", "`a. B` is code."])
    }

    func testABlockIsReadOnceItIsClosed() {
        let code = "Here:\n\n```swift\nlet a = 1. \nB. C\n```\n\nDone. Bye."
        XCTAssertEqual(pieces(code), ["Here:", "```swift\nlet a = 1. \nB. C\n```", "Done.", "Bye."])
        let item = "1. ```bash\nls. A\n```\nThen go."
        XCTAssertEqual(pieces(item), ["1. ```bash\nls. A\n```", "Then go."])
        let formula = "So:\n$$\nx = 1. Y\n\\\\[2pt]\n$$\nThat is it. OK."
        XCTAssertEqual(pieces(formula), ["So:", "$$\nx = 1. Y\n\\\\[2pt]\n$$", "That is it.", "OK."])
    }

    func testATableIsReadWhole() {
        let table = "| A | B |\n|---|---|\n| One. Two | 2 |\n"
        XCTAssertEqual(pieces(table + "\nAfter it. End."), [table.trimmingCharacters(in: .whitespacesAndNewlines), "After it.", "End."])
    }

    /// However it arrives, every word is read once and in order.
    func testNothingIsLostOrReadTwice() {
        let text = "# Title\n\nHello **there. You** are $5. OK? \"Yes.\" She said.\n\n- a. B\n* c. D\n\n> Quote. End.\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\n~~~\ncode\n~~~\nLast [1]. Bye (see. This"
        let whole = text.filter { !$0.isWhitespace }
        for step in 1...40 {
            XCTAssertEqual(pieces(text, by: step).joined().filter { !$0.isWhitespace }, whole, "\(step) at a time")
        }
    }

    func testAToolsMarkerIsWaitedOut() {
        var answer = SpokenAnswer()
        XCTAssertEqual(answer.next(in: "Let me look.\n\n_🔧 search_\n", isWhole: false), "Let me look.\n\n")
        XCTAssertNil(answer.next(in: "Let me look.", isWhole: false))
        XCTAssertEqual(answer.next(in: "Let me look.\n\nIt rains. So", isWhole: false)?.trimmingCharacters(in: .whitespacesAndNewlines), "It rains.")
    }

    /// The finished message can differ from what came in.
    func testAChangedAnswerGoesOnFromTheLineThatChanged() {
        var answer = SpokenAnswer()
        XCTAssertNotNil(answer.next(in: "One.\nTwo is here. Thr", isWhole: false))
        XCTAssertNil(answer.next(in: "One.\nTwo was there. Three.", isWhole: false))
        XCTAssertEqual(answer.next(in: "One.\nTwo was there. Three.", isWhole: true), "Two was there. Three.")
    }
}
