//
//  SpeakableTextTests.swift
//  LocalMindTests
//
//  What read-aloud says: markdown is formatting, not words.
//

import AVFoundation
import XCTest
@testable import LocalMind

final class SpeakableTextTests: XCTestCase {

    private func spoken(_ markdown: String) -> String {
        VoiceManager.speakableText(from: markdown)
    }

    func testABlankToFillInIsAPause() {
        XCTAssertEqual(spoken("• I _____ a student."), "I … a student.")
        XCTAssertEqual(spoken("Name: ____ Date: ____"), "Name: … Date: …")
    }

    /// The numbers that point to an answer's sources aren't words of it.
    func testSourceNumbersAreNotRead() {
        XCTAssertEqual(spoken("Paris [1]. Lyon[2][3], Nice[1, 2] and Metz [^4]."), "Paris. Lyon, Nice and Metz.")
        XCTAssertEqual(spoken("Between [0, 1] and [1, 2], as in `list[1]`.\n\n[1] The atlas"),
                       "Between [0, 1] and [1, 2], as in list[1].\n\n[1] The atlas")
        XCTAssertEqual(spoken("Paris[1].\n\n[1]: https://example.com/atlas"), "Paris.")
    }

    func testATitlesUnderlineIsNotRead() {
        XCTAssertEqual(spoken("Results\n=======\nAll good."), "Results\nAll good.")
    }

    func testEmojiAreNotReadByName() {
        XCTAssertEqual(spoken("✅ Done. Nice work 🎉!"), "Done. Nice work!")
        XCTAssertEqual(spoken("- 1️⃣ Mix\n- ❤️ Bake 5 minutes"), "1 Mix\nBake 5 minutes")
        XCTAssertEqual(spoken("Costs £5 © 2026 → done"), "Costs £5 © 2026 → done")
        XCTAssertEqual(spoken("👍"), "👍")
    }

    func testLinksWithBracketsInTheirAddressAreReadByTheirText() {
        XCTAssertEqual(spoken("See [Mars](https://example.com/Mars_(planet)) tonight."), "See Mars tonight.")
    }

    func testTheVoiceIsInTheSameLanguageAndNoWorse() throws {
        guard let standard = AVSpeechSynthesisVoice(language: "en-US") else { throw XCTSkip("no voices here") }
        let best = VoiceManager.bestVoice(like: standard)
        XCTAssertEqual(best.language, standard.language)
        XCTAssertGreaterThanOrEqual(best.quality.rawValue, standard.quality.rawValue)
    }

    func testEmphasisMarkersAreSilent() {
        XCTAssertEqual(spoken("**Bold** and *italic* and ~~gone~~"), "Bold and italic and gone")
    }

    func testNestedAndUnderscoredEmphasisIsSilentToo() {
        XCTAssertEqual(spoken("***Very*** important"), "Very important")
        XCTAssertEqual(spoken("**Keep the *old* one**"), "Keep the old one")
        XCTAssertEqual(spoken("__Note__: this is _new_"), "Note: this is new")
        XCTAssertEqual(spoken("Set max_token_count"), "Set max_token_count")
    }

    func testTaskBoxesAndClosingHashesAreNotSpelledOut() {
        XCTAssertEqual(spoken("## Plan ##\n- [ ] Buy milk\n- [x] Call Ana"), "Plan\nBuy milk\nDone: Call Ana")
        XCTAssertEqual(spoken("# Learning C#"), "Learning C#")
    }

    func testMultiplicationIsNotTakenForEmphasis() {
        XCTAssertEqual(spoken("5*3*2 is 30"), "5*3*2 is 30")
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

    func testCachedParseMatchesParse() {
        let text = "# Title\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nDone."
        XCTAssertEqual(MessageMarkdownView.cachedParse(text), MessageMarkdownView.parse(text))
        XCTAssertEqual(MessageMarkdownView.cachedParse(text), MessageMarkdownView.parse(text), "and again, from the cache")
        XCTAssertEqual(MessageMarkdownView.cachedParse(text, isArriving: true), MessageMarkdownView.parse(text), "while it comes in, too")
    }

    func testPipesOutsideATableAreLeftBe() {
        XCTAssertEqual(spoken("If |x| = 3 then x is 3 or -3."), "If |x| = 3 then x is 3 or -3.")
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

    func testALongerFenceHoldsShorterOnes() {
        let blocks = MessageMarkdownView.parse("""
        Here's the README:
        ````markdown
        # Tool
        ```sh
        make
        ```
        ````
        That's it.
        """)
        XCTAssertEqual(blocks, [
            .text("Here's the README:"),
            .code(language: "markdown", code: "# Tool\n```sh\nmake\n```"),
            .text("That's it.")
        ])
    }

    func testTildeFencesAreCode() {
        XCTAssertEqual(MessageMarkdownView.parse("~~~python\nprint(1)\n~~~"), [.code(language: "python", code: "print(1)")])
    }

    func testTripleBackticksInsideALineStayText() {
        XCTAssertEqual(MessageMarkdownView.parse("Use ```x``` here"), [.text("Use ```x``` here")])
    }

    func testAFenceAtTheEndOfTheLastCodeLineClosesTheBlock() {
        XCTAssertEqual(
            MessageMarkdownView.parse("```python\nprint(1)```\nDone."),
            [.code(language: "python", code: "print(1)"), .text("Done.")]
        )
    }

    func testAnUnclosedFenceRunsToTheEnd() {
        XCTAssertEqual(MessageMarkdownView.parse("```swift\nlet a = 1"), [.code(language: "swift", code: "let a = 1")])
    }

    func testWindowsLineEndingsStillCloseTheFence() {
        XCTAssertEqual(
            MessageMarkdownView.parse("```sh\r\nls\r\n```\r\nDone."),
            [.code(language: "sh", code: "ls"), .text("Done.")]
        )
    }

    func testAnAttachedFileKeepsItsOwnFences() {
        let file = "Notes\n```sh\nmake\n```\nEnd"
        let fenced = MarkdownFence.fenced(file)
        XCTAssertTrue(fenced.hasPrefix("````\n"))
        XCTAssertEqual(MessageMarkdownView.parse("📄 notes.md:\n" + fenced), [
            .attachment(name: "notes.md", text: file)
        ])
        XCTAssertTrue(MarkdownFence.fenced("plain").hasPrefix("```\n"))
    }

    func testAttachmentsFoldButLabelledCodeStaysCode() {
        XCTAssertEqual(MessageMarkdownView.parse("Summarize this\n\n📄 q3 report.pdf:\n```\nRevenue up\n```\nThanks"), [
            .text("Summarize this"),
            .attachment(name: "q3 report.pdf", text: "Revenue up"),
            .text("Thanks")
        ])
        XCTAssertEqual(MessageMarkdownView.parse("📄 main.swift:\n```swift\nlet a = 1\n```"), [
            .text("📄 main.swift:"),
            .code(language: "swift", code: "let a = 1")
        ])
        XCTAssertEqual(
            MarkdownHTML.html(from: "📄 a<b>.txt:\n```\nx < y\n```"),
            "<details class=\"attachment\"><summary>📄 a&lt;b&gt;.txt</summary><pre><code>x &lt; y</code></pre></details>"
        )
        XCTAssertEqual(AttachmentBlockView.size(of: "one line"), "8 characters")
        XCTAssertEqual(AttachmentBlockView.size(of: "a\nb\nc"), "3 lines")
    }

    func testReadingAloudSkipsTheWholeOuterBlock() {
        let spoken = VoiceManager.speakableText(from: "See:\n````md\n```sh\nrm -rf build\n```\n````\nDone.")
        XCTAssertFalse(spoken.contains("rm"))
        XCTAssertTrue(spoken.contains("Code omitted."))
        XCTAssertTrue(spoken.hasSuffix("Done."))
    }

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

    func testAHeadingKeepsAHashThatIsPartOfAWord() {
        XCTAssertEqual(MessageMarkdownView.parse("## Learning C#"), [.heading(level: 2, text: "Learning C#")])
        XCTAssertEqual(MessageMarkdownView.parse("# F# ##"), [.heading(level: 1, text: "F#")])
        XCTAssertEqual(MessageMarkdownView.headingText(of: "### Usage ###", level: 3), "Usage")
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
            .list([MarkdownListItem(level: 0, marker: "1.", text: "Install it:")]),
            .code(language: "sh", code: "brew install tool\n  --verbose")
        ])
    }

    func testListsNestAndWrappedLinesJoinTheirItem() {
        let blocks = MessageMarkdownView.parse("""
        You'll need:
        - Xcode
          from the App Store
            - Command Line Tools
        - Homebrew

        1. Clone it
        2) Build
        Done.
        """)
        XCTAssertEqual(blocks, [
            .text("You'll need:"),
            .list([
                MarkdownListItem(level: 0, marker: "•", text: "Xcode from the App Store"),
                MarkdownListItem(level: 1, marker: "◦", text: "Command Line Tools"),
                MarkdownListItem(level: 0, marker: "•", text: "Homebrew"),
                MarkdownListItem(level: 0, marker: "1.", text: "Clone it"),
                MarkdownListItem(level: 0, marker: "2)", text: "Build")
            ]),
            .text("Done.")
        ])
    }

    func testBlockQuotesAreLiftedOut() {
        let blocks = MessageMarkdownView.parse("""
        As the docs say:
        > Keep the **model** loaded
        >but not forever.
        That's it.
        """)
        XCTAssertEqual(blocks, [
            .text("As the docs say:"),
            .quote("Keep the **model** loaded\nbut not forever."),
            .text("That's it.")
        ])
    }

    func testTaskItemsBecomeCheckboxes() {
        let blocks = MessageMarkdownView.parse("- [ ] Write tests\n- [x] Ship")
        XCTAssertEqual(blocks, [.list([
            MarkdownListItem(level: 0, marker: "☐", text: "Write tests"),
            MarkdownListItem(level: 0, marker: "☑", text: "Ship")
        ])])
    }

    func testEmphasisNumbersAndRulesAreNotListItems() {
        XCTAssertNil(MessageMarkdownView.listMarker(in: "*Note:* this matters"))
        XCTAssertNil(MessageMarkdownView.listMarker(in: "3.5 GHz is plenty"))
        XCTAssertNil(MessageMarkdownView.listMarker(in: "+1 to that"))
        XCTAssertEqual(MessageMarkdownView.parse("Above\n\n* * *\n\nBelow"), [.text("Above"), .rule, .text("Below")])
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

    func testBreakTagsInATableCellBecomeLines() {
        let blocks = MessageMarkdownView.parse("| a | b |\n|---|---|\n| one<br>two <BR /> three | write `<br>` |")
        guard case .table(let table)? = blocks.first else { return XCTFail("expected a table") }
        XCTAssertEqual(table.rows, [["one\ntwo\nthree", "write `<br>`"]])
    }

    func testAListOrCodeInAQuoteIsShownAsOne() {
        XCTAssertNil(MessageMarkdownView.quotedBlocks("Just **words**\nover two lines"))
        XCTAssertEqual(MessageMarkdownView.quotedBlocks("To do:\n- one\n\n```sh\nls\n```"), [
            .text("To do:"),
            .list([MarkdownListItem(level: 0, marker: "•", text: "one")]),
            .code(language: "sh", code: "ls")
        ])
        XCTAssertNil(MessageMarkdownView.quotedBlocks(String(repeating: "> ", count: 500) + "deep"))
        XCTAssertTrue(MarkdownHTML.html(from: "> - one\n> - two").hasPrefix("<blockquote><div class=\"list\">"))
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

final class MarkdownHTMLTests: XCTestCase {

    func testOnlyWebAndMailLinksOpenFromAnswers() throws {
        for link in ["https://example.com", "HTTP://example.com/a", "mailto:someone@example.com"] {
            XCTAssertTrue(MarkdownHTML.isOpenableLink(try XCTUnwrap(URL(string: link))), link)
        }
        for link in ["localmind://ask?prompt=delete", "file:///Applications/Calculator.app",
                     "shortcuts://run-shortcut?name=x", "javascript:alert(1)", "relative/path"] {
            XCTAssertFalse(MarkdownHTML.isOpenableLink(try XCTUnwrap(URL(string: link))), link)
        }
    }

    func testInlineMarkdownBecomesTagsAndTextIsEscaped() {
        XCTAssertEqual(
            MarkdownHTML.inline("**Bold**, *soft* and `a<b`"),
            "<strong>Bold</strong>, <em>soft</em> and <code>a&lt;b</code>"
        )
    }

    func testOnlyWebAndMailLinksStayLinks() {
        XCTAssertEqual(
            MarkdownHTML.inline("[docs](https://example.com/a?b=1&c=2)"),
            #"<a href="https://example.com/a?b=1&amp;c=2">docs</a>"#
        )
        XCTAssertFalse(MarkdownHTML.inline("[click](javascript:alert(1))").contains("<a"))
    }

    func testRawHTMLInAMessageIsShownNotRun() {
        let html = MarkdownHTML.html(from: "Try <script>alert(1)</script> here")
        XCTAssertFalse(html.contains("<script"))
    }

    func testBlocksBecomeTheirElements() {
        let html = MarkdownHTML.html(from: """
        ## Plan
        - first
        - second

        | Step | Time |
        |------|-----:|
        | Build | 2m |

        > careful
        ```sh
        make <all>
        ```
        """)
        XCTAssertTrue(html.contains("<h3>Plan</h3>"))
        XCTAssertTrue(html.contains(#"<span class="marker">•</span><span>first</span>"#))
        XCTAssertTrue(html.contains(#"<th style="text-align: right">Time</th>"#))
        XCTAssertTrue(html.contains(#"<td style="text-align: left">Build</td>"#))
        XCTAssertTrue(html.contains("<blockquote>careful</blockquote>"))
        XCTAssertTrue(html.contains(#"<pre data-language="sh"><code>make &lt;all&gt;</code></pre>"#))
    }

    func testRemoteImagesAreLinkedNotLoaded() {
        let html = MarkdownHTML.html(from: "![chart](https://example.com/c.png)")
        XCTAssertFalse(html.contains("<img"))
        XCTAssertTrue(html.contains(#"<a href="https://example.com/c.png">"#))
    }
}

final class ConversationExportTests: XCTestCase {

    private func sample() -> [ChatMessage] {
        var answer = ChatMessage(role: .assistant, content: "**Done.**")
        answer.agentName = "Researcher"
        answer.agentEmoji = "🔎"
        return [
            ChatMessage(role: .system, content: "internal instructions"),
            ChatMessage(role: .user, content: "Summarize this", attachedFileName: "report.pdf"),
            ChatMessage(role: .tool, content: "{\"raw\": true}"),
            answer,
            ChatMessage(role: .assistant, content: "Plain answer"),
        ]
    }

    func testAnswersAreLabelledWithTheAgentThatGaveThem() {
        let messages = sample()
        XCTAssertEqual(ConversationExport.speaker(for: messages[1]), "You")
        XCTAssertEqual(ConversationExport.speaker(for: messages[3]), "🔎 Researcher")
        XCTAssertEqual(ConversationExport.speaker(for: messages[4]), "LocalMind")
    }

    func testMarkdownLeavesOutWorkingTurnsAndNotesAttachments() {
        let markdown = ConversationExport.markdown(title: "Trip", messages: sample())
        XCTAssertTrue(markdown.hasPrefix("# Trip\n\n_Exported "))
        XCTAssertTrue(markdown.contains("### You\n\n📎 report.pdf\n\nSummarize this\n\n"))
        XCTAssertTrue(markdown.contains("### 🔎 Researcher\n\n**Done.**\n\n"))
        XCTAssertTrue(markdown.contains("### LocalMind\n\nPlain answer\n\n"))
        XCTAssertFalse(markdown.contains("internal instructions"))
        XCTAssertFalse(markdown.contains("raw"))
    }

    func testPlainTextUsesUppercaseSpeakers() {
        let text = ConversationExport.plainText(title: "Trip", messages: sample())
        XCTAssertTrue(text.hasPrefix("Trip\n====\n\n"))
        XCTAssertTrue(text.contains("[YOU]\nAttached: report.pdf\nSummarize this\n\n"))
        XCTAssertTrue(text.contains("[🔎 RESEARCHER]\nDone.\n\n"), "answers lose their Markdown")
    }

    func testExportedAnswersNameTheirSourcesOnce() {
        var answer = ChatMessage(role: .assistant, content: "Feed it daily.")
        answer.sources = [
            MessageSource(documentName: "Sourdough — example.com", snippet: "a", webAddress: "https://example.com/sourdough"),
            MessageSource(documentName: "Notes [2024].pdf", snippet: "b"),
            MessageSource(documentName: "Notes [2024].pdf", snippet: "c")
        ]
        let markdown = ConversationExport.markdown(title: "Bread", messages: [answer])
        XCTAssertTrue(markdown.contains("Feed it daily.\n\nSources: [Sourdough — example.com](<https://example.com/sourdough>), Notes \\[2024\\].pdf\n\n"))
        let text = ConversationExport.plainText(title: "Bread", messages: [answer])
        XCTAssertTrue(text.contains("Feed it daily.\nSources: Sourdough — example.com (https://example.com/sourdough), Notes [2024].pdf\n\n"))
        let html = ConversationExport.htmlBody(messages: [answer])
        XCTAssertTrue(html.contains(#"<p class="sources">Sources: <a href="https://example.com/sourdough">Sourdough — example.com</a>, Notes [2024].pdf</p>"#))
    }

    func testTextExportsNoteAPictureWithoutInliningIt() {
        var picture = ChatMessage(role: .user, content: "What is this?")
        picture.imageData = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let markdown = ConversationExport.markdown(title: "Pic", messages: [picture])
        XCTAssertTrue(markdown.contains("### You\n\n🖼️ Picture attached\n\nWhat is this?\n\n"))
        XCTAssertFalse(markdown.contains("base64"))
        let text = ConversationExport.plainText(title: "Pic", messages: [picture])
        XCTAssertTrue(text.contains("[YOU]\nAttached: a picture\nWhat is this?\n\n"))
    }

    func testHTMLFormatsAnswersAndInlinesPictures() {
        var picture = ChatMessage(role: .user, content: "What is this?")
        picture.imageData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        let html = ConversationExport.htmlBody(messages: sample() + [picture])
        XCTAssertTrue(html.contains("<div class=\"role\">🔎 Researcher</div>"))
        XCTAssertTrue(html.contains("<p><strong>Done.</strong></p>"))
        XCTAssertTrue(html.contains("<p class=\"attachment\">📎 report.pdf</p>"))
        XCTAssertTrue(html.contains("<img src=\"data:image/png;base64,"))
        XCTAssertFalse(html.contains("internal instructions"))
        XCTAssertEqual(ConversationExport.imageDataURL(Data([0xFF, 0xD8, 0xFF]))?.hasPrefix("data:image/jpeg;base64,"), true)
        XCTAssertNil(ConversationExport.imageDataURL(Data()))
        XCTAssertEqual(ConversationExport.imageDataURL(Data("GIF89a".utf8))?.hasPrefix("data:image/gif;base64,"), true)
        XCTAssertEqual(ConversationExport.imageDataURL(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]))?.hasPrefix("data:image/png;base64,"), true)
    }

    func testExportFileNamesAreSafe() {
        XCTAssertEqual(ConversationExport.fileName(for: "Plan a trip"), "Plan_a_trip")
        XCTAssertEqual(ConversationExport.fileName(for: "Q3: revenue/costs"), "Q3-_revenue-costs")
        XCTAssertEqual(ConversationExport.fileName(for: ".hidden notes"), "hidden_notes")
        XCTAssertEqual(ConversationExport.fileName(for: "  \n "), "Conversation")
        XCTAssertEqual(ConversationExport.fileName(for: "🔗 Draft\nand review"), "🔗_Draft-and_review")
        XCTAssertEqual(ConversationExport.fileName(for: String(repeating: "a", count: 200)).count, 80)
        // Few letters to the eye, a thousand bytes to the disk.
        XCTAssertLessThan(ConversationExport.fileName(for: String(repeating: "👩‍👩‍👧‍👦", count: 60)).utf8.count, 240)
    }

    func testOlderChatsKeepTheAttachedFileTextOut() {
        let legacy = ChatMessage(
            role: .user,
            content: "Check the numbers\n\n📄 Attached file: q3.csv\nrevenue,100",
            attachedFileName: "q3.csv"
        )
        XCTAssertEqual(ConversationExport.visibleText(of: legacy), "Check the numbers")
        XCTAssertFalse(ConversationExport.markdown(title: "Q3", messages: [legacy]).contains("revenue"))
    }
}

final class MarkdownImageTests: XCTestCase {
    func testAnImageInCodeStaysText() {
        let text = "Write `![alt](cat.png)` to add a picture."
        XCTAssertEqual(MessageMarkdownView.parse(text), [.text(text)])
    }

    func testAnImagesTitleIsNotPartOfItsAddress() {
        XCTAssertEqual(
            MessageMarkdownView.parse("Use `x`: ![A cat](https://example.com/cat.png \"Tom\")"),
            [.text("Use `x`:"), .image(source: "https://example.com/cat.png", description: "A cat")]
        )
    }

    func testAnAddressWithBracketsIsWhole() {
        let mars = "https://example.com/wiki/Mars_(planet).png"
        XCTAssertEqual(
            MessageMarkdownView.parse("![Mars](\(mars)) is red."),
            [.image(source: mars, description: "Mars"), .text("is red.")]
        )
        XCTAssertEqual(MarkdownPlainText.convert("![Mars](\(mars)) is red."), "Mars is red.")
    }

    func testAPictureThatIsALinkLeavesNoMarkup() {
        XCTAssertEqual(
            MessageMarkdownView.parse("[![Build](https://example.com/b.svg)](https://example.com/ci) passing"),
            [.image(source: "https://example.com/b.svg", description: "Build"), .text("passing")]
        )
    }

    func testALargePictureInTheTextIsStillFound() {
        let data = "data:image/png;base64," + String(repeating: "iVBORw0K", count: 600_000)
        XCTAssertEqual(MessageMarkdownView.parse("![Chart](\(data))"), [.image(source: data, description: "Chart")])
    }
}

final class WrappingRowTests: XCTestCase {
    func testItemsCarryOnBelowWhenTheRowIsFull() {
        XCTAssertEqual(WrappingRow.lines(widths: [40, 40, 40], available: 100, spacing: 6), [[0, 1], [2]])
        XCTAssertEqual(WrappingRow.lines(widths: [40, 40, 40], available: .infinity, spacing: 6), [[0, 1, 2]])
        XCTAssertEqual(WrappingRow.lines(widths: [200, 40], available: 100, spacing: 6), [[0], [1]])
        XCTAssertEqual(WrappingRow.lines(widths: [], available: 100, spacing: 6), [])
    }
}

final class OnDeviceSpeechMessageTests: XCTestCase {
    func testNamesTheLanguageAndPromisesNothingLeavesTheMac() {
        let message = VoiceManager.noOnDeviceRecognitionMessage(for: Locale(identifier: "fr_FR"))
        let language = Locale.current.localizedString(forIdentifier: "fr_FR") ?? "fr_FR"
        XCTAssertTrue(message.contains(language))
        XCTAssertTrue(message.contains("won't send your voice"))
        XCTAssertTrue(message.contains("Dictation"))
    }
}
