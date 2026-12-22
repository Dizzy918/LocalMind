//
//  MarkdownPlainTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class MarkdownPlainTextTests: XCTestCase {
    func testHeadingsQuotesAndBulletsLoseTheirMarkers() {
        let markdown = """
        ## Steps ##
        > A quote
        > > nested
        - first
          * second
        1. numbered
        - [ ] to do
        - [x] done
        """
        XCTAssertEqual(MarkdownPlainText.convert(markdown), """
        Steps
        A quote
        nested
        • first
          • second
        1. numbered
        ☐ to do
        ☑ done
        """)
    }

    func testEmphasisGoesButArithmeticAndSnakeCaseStay() {
        XCTAssertEqual(MarkdownPlainText.inline("**bold**, *italic*, ***both***, __strong__, ~~gone~~ and _under_"),
                       "bold, italic, both, strong, gone and under")
        XCTAssertEqual(MarkdownPlainText.inline("2 * 3 * 4 = 24"), "2 * 3 * 4 = 24")
        XCTAssertEqual(MarkdownPlainText.inline("call snake_case_name"), "call snake_case_name")
    }

    func testEmphasisAroundCode() {
        XCTAssertEqual(MarkdownPlainText.inline("**Run `make` first**, then *see `a*b*c`*"), "Run make first, then see a*b*c")
        XCTAssertEqual(MarkdownPlainText.inline("`` a`b `` and `c"), "a`b and `c")
    }

    func testMarksThatAreNotEmphasis() {
        XCTAssertEqual(MarkdownPlainText.inline("Password: ********"), "Password: ********")
        XCTAssertEqual(MarkdownPlainText.inline("这是*重点*内容"), "这是重点内容")
        XCTAssertEqual(MarkdownPlainText.convert("one\\\ntwo"), "one\ntwo")
        XCTAssertEqual(MarkdownPlainText.inline("[a](<https://a.org/x y>) or <bo@example.com>"), "a (https://a.org/x y) or bo@example.com")
    }

    func testLinksKeepTheirWordsAndAddress() {
        XCTAssertEqual(MarkdownPlainText.inline("See [the docs](https://a.com/x)."), "See the docs (https://a.com/x).")
        XCTAssertEqual(MarkdownPlainText.inline("<https://b.com> and [https://c.com](https://c.com)"),
                       "https://b.com and https://c.com")
        XCTAssertEqual(MarkdownPlainText.inline("![a cat](cat.png)"), "a cat")
    }

    func testInlineCodeKeepsWhatsInsideUntouched() {
        XCTAssertEqual(MarkdownPlainText.inline("Run `**not bold**` then **this**"), "Run **not bold** then this")
        XCTAssertEqual(MarkdownPlainText.inline("``a ` b``"), "a ` b")
    }

    func testCodeBlocksKeepTheirTextWithoutFences() {
        let markdown = """
        Try:
        ```python
        # not a heading
        print("**hi**")
        ```
        Done.
        """
        XCTAssertEqual(MarkdownPlainText.convert(markdown), """
        Try:
        # not a heading
        print("**hi**")
        Done.
        """)
    }

    func testTablesBecomeTabSeparatedRows() {
        let markdown = """
        | Name | Score |
        |:-----|------:|
        | **Ana** | 3 \\| 4 |
        """
        XCTAssertEqual(MarkdownPlainText.convert(markdown), "Name\tScore\nAna\t3 | 4")
    }

    func testATableWithoutOuterPipesStillBecomesColumns() {
        let markdown = """
        City | Rain
        --- | ---
        Oslo | *lots*

        After.
        """
        XCTAssertEqual(MarkdownPlainText.convert(markdown), "City\tRain\nOslo\tlots\n\nAfter.")
    }

    func testAbsoluteValuesArentTakenForATable() {
        XCTAssertEqual(MarkdownPlainText.convert("If |x| = 3, then x = ±3"), "If |x| = 3, then x = ±3")
        XCTAssertEqual(MarkdownPlainText.convert("|x| = 3"), "|x| = 3")
    }

    func testRulesBecomeBlankLines() {
        XCTAssertEqual(MarkdownPlainText.convert("Above\n\n---\n\nBelow"), "Above\n\n\n\nBelow")
    }

    func testAnAnswerCopiedAsPlainTextLeavesOutItsThinking() {
        let answer = ChatMessage(role: .assistant, content: "<think>Hmm.</think>\n\n**Yes** — see [here](https://x.org).")
        XCTAssertEqual(ConversationExport.plainText(of: answer), "Yes — see here (https://x.org).")
    }

    func testOneLineFlattensAndCuts() {
        XCTAssertEqual(MarkdownPlainText.oneLine("# Title\n\n**Bold**   words\nhere", limit: 100), "Title Bold words here")
        XCTAssertEqual(MarkdownPlainText.oneLine("one two three four", limit: 8), "one two…")
    }

    func testABreakInATableCellKeepsTheRowOnOneLine() {
        XCTAssertEqual(MarkdownPlainText.convert("| a | b |\n|---|---|\n| one<br>two | 3 |"), "a\tb\none two\t3")
    }

    func testBlanksToFillInAreKept() {
        for blanks in ["I _____ a student.", "She ___ and he ___ (to go).", "Name: ____ Date: ____", "a __ b __ c", "~~~~~~ x ~~~~~~"] {
            XCTAssertEqual(MarkdownPlainText.inline(blanks), blanks)
        }
        XCTAssertEqual(MarkdownPlainText.inline("__bold__, ___both___ and ~~gone~~: ____"), "bold, both and gone: ____")
        XCTAssertEqual(MarkdownPlainText.inline("`Use `code` in it` and `` `a` ``"), "Use code in it and `a`")
    }
}
