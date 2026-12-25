//
//  CitationLinksTests.swift
//  LocalMindTests
//
//  The numbers of an answer's passages, as links to them.
//

import XCTest
@testable import LocalMind

final class CitationLinksTests: XCTestCase {

    func testNumbersOfPassagesBecomeLinks() {
        func linked(_ text: String) -> String { CitationLinks.linking(text, count: 4) }
        XCTAssertEqual(linked("Dogs are welcome [2]."), "Dogs are welcome [[2]](passage:2).")
        XCTAssertEqual(linked("Both[1][3]"), "Both[[1]](passage:1)[[3]](passage:3)")
        XCTAssertEqual(linked("Both [1, 3]"), "Both [[1]](passage:1)[[3]](passage:3)")
        XCTAssertEqual(linked("Yes 【2†source】"), "Yes [[2]](passage:2)")
        for untouched in [
            "Seven [7]", "In `a[1]` and [1](https://example.com)", "```swift\nlet b = a[1]\n```", "Range [0, 1]",
            #"\[1\]"#, "See [1].\n\n[1]: https://example.com", "- [x] done", "[1]: note",
        ] {
            XCTAssertEqual(linked(untouched), untouched)
        }
        XCTAssertEqual(CitationLinks.linking("One [1]", count: 0), "One [1]")
    }

    /// What was between two prices was taken for a formula.
    func testNumbersBesidePricesAndFormulas() {
        func linked(_ text: String) -> String { CitationLinks.linking(text, count: 4) }
        XCTAssertEqual(
            linked("The rent is $500 [1] and the deposit $800 [2]."),
            "The rent is $500 [[1]](passage:1) and the deposit $800 [[2]](passage:2)."
        )
        XCTAssertEqual(linked("(US$500 [1]/US$800 [2])"), "(US$500 [[1]](passage:1)/US$800 [[2]](passage:2))")
        XCTAssertEqual(linked("$n$ items [1]"), "$n$ items [[1]](passage:1)")
        for formula in ["$x[1]$", "$$x[1]$$", #"$\frac{x[1]}{2} $"#] { XCTAssertEqual(linked(formula), formula) }
    }

    func testRangesAndNumbersBeforeAColon() {
        func linked(_ text: String) -> String { CitationLinks.linking(text, count: 4) }
        XCTAssertEqual(CitationLinks.numbers(in: "Seen often [1-3].", count: 4), [1, 2, 3])
        XCTAssertEqual(linked("Both [1; 2]"), "Both [[1]](passage:1)[[2]](passage:2)")
        XCTAssertEqual(linked("According to [2]: no pets."), "According to [[2]](passage:2): no pets.")
        for untouched in ["They won [2-1]", "Years [3-9]", "  [1]: note"] { XCTAssertEqual(linked(untouched), untouched) }
    }

    func testTheNumbersAnAnswerNames() {
        XCTAssertEqual(CitationLinks.numbers(in: "A [1], b [3, 1] and c [9]. `x[2]`", count: 4), [1, 3])
        XCTAssertEqual(CitationLinks.number(of: URL(string: "passage:12")!), 12)
        XCTAssertNil(CitationLinks.number(of: URL(string: "localmind://ask?prompt=1")!))
    }

    func testAnExportListsTheNumbersOnlyWhenTheAnswerHasThem() {
        var answer = ChatMessage(role: .assistant, content: "Dogs are welcome [2].")
        answer.sources = [
            MessageSource(documentName: "Notes.md", snippet: "a"),
            MessageSource(documentName: "Lease.pdf", snippet: "b", page: 4),
        ]
        func sources() -> String {
            ConversationExport.plainText(title: "Chat", messages: [answer]).components(separatedBy: "\n").first { $0.hasPrefix("Sources") } ?? ""
        }
        XCTAssertEqual(sources(), "Sources: [1] Notes.md, [2] Lease.pdf, p. 4")
        answer.content = "Dogs are welcome."
        XCTAssertEqual(sources(), "Sources: Notes.md, Lease.pdf, p. 4")
    }

    /// The link reads "[2]", with its brackets.
    func testTheLinkShowsItsNumber() throws {
        let text = try AttributedString(markdown: CitationLinks.linking("Welcome [2].", count: 2))
        XCTAssertEqual(String(text.characters), "Welcome [2].")
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["passage:2"])
    }
}
