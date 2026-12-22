//
//  InlineTagsTests.swift
//  LocalMindTests
//
//  The bits of HTML models mix into Markdown, and escaped marks.
//

import XCTest
@testable import LocalMind

final class InlineTagsTests: XCTestCase {

    func testRaisedAndLoweredTextIsWritten() {
        XCTAssertEqual(InlineTags.replacing(in: "H<sub>2</sub>O and x<sup>2</sup>"), "H₂O and x²")
        XCTAssertEqual(InlineTags.replacing(in: "e<sup>-qX</sup>"), "e^(-qX)")
        XCTAssertEqual(InlineTags.replacing(in: "so it says<sup>[1]</sup>"), "so it says[1]")
    }

    func testFormattingTagsBecomeMarkdown() {
        XCTAssertEqual(InlineTags.replacing(in: "<b>Bold</b> and <EM>slanted</EM>, <b><i>both</i></b>"), "**Bold** and *slanted*, ***both***")
        XCTAssertEqual(InlineTags.replacing(in: "Press <kbd>Esc</kbd>"), "Press Esc")
        XCTAssertEqual(MessageMarkdownView.parse("<details>\n<summary>More</summary>\n\nText\n</details>"), [.text("**More**\n\nText")])
    }

    func testALineBreakStaysInItsItem() {
        XCTAssertEqual(MessageMarkdownView.parse("- a<br>b<br/>\n- c"), [.list([
            MarkdownListItem(level: 0, marker: "•", text: "a\u{2028}b"), MarkdownListItem(level: 0, marker: "•", text: "c")
        ])])
        XCTAssertEqual(MarkdownPlainText.convert("one<br>two"), "one\ntwo")
        XCTAssertEqual(MarkdownHTML.inline("one\u{2028}two"), "one<br>two")
        XCTAssertEqual(VoiceManager.speakableText(from: "one<br>H<sub>2</sub>O"), "one\nH₂O")
    }

    func testHTMLAndCodeAreLeftAlone() {
        for text in ["<p>Hi <b>x</b></p>", "Array<String> <b>x</b>", "Use `<b>` here", "a < b and c > d", "<https://example.com>"] {
            XCTAssertEqual(InlineTags.replacing(in: text), text)
        }
        XCTAssertEqual(InlineTags.replacing(in: "`<b>x</b>` is <b>x</b>"), "`<b>x</b>` is **x**")
    }

    func testEscapedMarksLoseTheirBackslash() {
        XCTAssertEqual(MarkdownPlainText.convert(#"snake\_case, \*literal\* and 5 \* 3"#), "snake_case, *literal* and 5 * 3")
        XCTAssertEqual(MarkdownPlainText.convert(#"costs \$5"#), "costs $5")
        XCTAssertEqual(MarkdownPlainText.convert(#"`a\_b` in C:\Users\bob"#), #"a\_b in C:\Users\bob"#)
        XCTAssertEqual(MarkdownPlainText.convert("Q&amp;A, 1 &lt; 2"), "Q&A, 1 < 2")
        XCTAssertEqual(VoiceManager.speakableText(from: #"snake\_case"#), "snake_case")
    }
}
