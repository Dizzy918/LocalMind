//
//  SpeakableTextTests.swift
//  LocalMindTests
//
//  What read-aloud says: markdown is formatting, not words.
//

import XCTest
@testable import LocalMind

final class SpeakableTextTests: XCTestCase {

    private func spoken(_ markdown: String) -> String {
        VoiceManager.speakableText(from: markdown)
    }

    func testEmphasisMarkersAreSilent() {
        XCTAssertEqual(spoken("**Bold** and *italic* and ~~gone~~"), "Bold and italic and gone")
    }

    func testMultiplicationIsNotTakenForEmphasis() {
        XCTAssertEqual(spoken("2 * 3 * 4"), "2 * 3 * 4")
    }

    func testHeadingsQuotesAndListsLoseTheirMarkers() {
        XCTAssertEqual(spoken("# Title\n> quoted\n- one\n2. two"), "Title\nquoted\none\ntwo")
    }

    func testLinksAndImagesAreReadByTheirText() {
        XCTAssertEqual(spoken("See [the docs](https://example.com) ![a chart](c.png)"), "See the docs a chart")
    }

    func testBareURLsAreNotSpelledOut() {
        XCTAssertEqual(spoken("Go to https://example.com/a/b?c=1 now"), "Go to link now")
    }

    func testCodeBlocksAreSkippedAndInlineCodeIsRead() {
        let result = spoken("Run `ls` first.\n```swift\nlet secret = 42\n```\nDone.")
        XCTAssertTrue(result.hasPrefix("Run ls first."))
        XCTAssertTrue(result.contains("Code omitted."))
        XCTAssertTrue(result.hasSuffix("Done."))
        XCTAssertFalse(result.contains("secret"))
        XCTAssertFalse(result.contains("`"))
    }

    func testUnterminatedCodeBlockIsSkipped() {
        XCTAssertFalse(spoken("Here:\n```\nprint(1)").contains("print"))
    }

    func testTablesAreReadAsCells() {
        let result = spoken("| Name | Age |\n|---|---|\n| Ana | 30 |")
        XCTAssertEqual(result, "Name, Age\nAna, 30")
    }

    func testRulesAreSilent() {
        XCTAssertEqual(spoken("Above\n\n---\n\nBelow"), "Above\n\nBelow")
    }

    func testReasoningIsNotRead() {
        XCTAssertEqual(spoken("<think>Let me think.</think>The answer is 4."), "The answer is 4.")
    }

    func testPlainTextIsUnchanged() {
        XCTAssertEqual(spoken("Hello there. How are you?"), "Hello there. How are you?")
    }
}

final class MarkdownBlockParsingTests: XCTestCase {

    func testHeadingsAndRulesAreLiftedOut() {
        let blocks = MessageMarkdownView.parse("""
        ## Setup
        Install it with **brew**.

        ---
        ### Usage ###
        Run `tool`.
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "Setup"),
            .text("Install it with **brew**."),
            .rule,
            .heading(level: 3, text: "Usage"),
            .text("Run `tool`.")
        ])
    }

    func testHashtagsAndCodeAreNotHeadings() {
        let blocks = MessageMarkdownView.parse("""
        #swift is fun
        ```sh
        # a shell comment
        ```
        """)
        XCTAssertEqual(blocks, [
            .text("#swift is fun"),
            .code(language: "sh", code: "# a shell comment")
        ])
    }

    func testCodeKeepsTheIndentOfItsFirstLine() {
        let blocks = MessageMarkdownView.parse("Inside the method:\n```python\n    return total\n```")
        XCTAssertEqual(blocks.last, .code(language: "python", code: "    return total"))
    }

    func testCodeInAListItemLosesTheFencesIndent() {
        let blocks = MessageMarkdownView.parse("""
        1. Install it:
           ```sh
           brew install tool
             --verbose
           ```
        """)
        XCTAssertEqual(blocks, [
            .text("1. Install it:"),
            .code(language: "sh", code: "brew install tool\n  --verbose")
        ])
    }

    func testTableSeparatorIsNotARule() {
        let blocks = MessageMarkdownView.parse("| a | b |\n|---|---|\n| 1 | 2 |")
        XCTAssertFalse(blocks.contains(.rule))
    }

    func testPipeTablesBecomeTables() {
        let blocks = MessageMarkdownView.parse("""
        Here's the comparison:
        | Model | Size | Notes |
        |:------|-----:|:-----:|
        | Llama | 8B | **fast** |
        | Qwen | 14B |
        Pick one.
        """)
        XCTAssertEqual(blocks, [
            .text("Here's the comparison:"),
            .table(MarkdownTable(
                header: ["Model", "Size", "Notes"],
                alignments: [.leading, .trailing, .center],
                rows: [["Llama", "8B", "**fast**"], ["Qwen", "14B", ""]]
            )),
            .text("Pick one.")
        ])
    }

    func testTableCellsKeepEscapedPipesAndAllowNoOuterPipes() {
        XCTAssertEqual(MessageMarkdownView.tableCells("a \\| b | c"), ["a | b", "c"])
        XCTAssertEqual(MessageMarkdownView.tableCells("| `x` | y |"), ["`x`", "y"])
    }

    func testAPipeWithoutADelimiterRowIsJustText() {
        let blocks = MessageMarkdownView.parse("Use a | b for either.\nThat's all.")
        XCTAssertEqual(blocks, [.text("Use a | b for either.\nThat's all.")])
    }

    func testDelimiterWithTheWrongCellCountIsNotATable() {
        let blocks = MessageMarkdownView.parse("| a | b |\n|---|")
        XCTAssertEqual(blocks, [.text("| a | b |\n|---|")])
    }
}
