//
//  MarkdownBlockTests.swift
//  LocalMindTests
//
//  Found by reading the examples of GitHub's Markdown spec with the chat's
//  own parser.
//

import XCTest
@testable import LocalMind

final class MarkdownBlockTests: XCTestCase {
    private func items(_ block: MarkdownBlock?) -> [String] {
        guard case .list(let items) = block else { return [] }
        return items.map { "\($0.level) \($0.marker) \($0.text)" }
    }

    func testCodeRightAfterAListMarker() {
        let blocks = MessageMarkdownView.parse("""
        1. ```bash
           npm install
             --save
           ```
        2. Then **run** it.

        Done.
        """)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(items(blocks.first), ["0 1. "])
        XCTAssertEqual(blocks[1], .code(language: "bash", code: "npm install\n  --save"))
        XCTAssertEqual(items(blocks[2]), ["0 2. Then **run** it."])
        XCTAssertEqual(blocks[3], .text("Done."))
        XCTAssertEqual(MarkdownPlainText.convert("1. ```\n   ls\n   ```\n2. Next"), "1. \nls\n2. Next")

        // About fences, not one.
        XCTAssertEqual(MessageMarkdownView.parse("- ``` starts a block").count, 1)
        XCTAssertEqual(items(MessageMarkdownView.parse("- ```ls``` lists files").first), ["0 • ```ls``` lists files"])
    }

    func testAFenceIndentedWithATab() {
        XCTAssertEqual(MessageMarkdownView.parse("1. Run\n\n\t```sh\n\tls\n\t\tx\n\t```").last,
                       .code(language: "sh", code: "ls\n\tx"))
    }

    func testTheLanguageOfAFence() {
        func language(_ info: String) -> String? { MarkdownFence(openingLine: "```" + info)?.language }
        XCTAssertEqual(language("python title=\"app.py\""), "python")
        XCTAssertEqual(language("{.python .numberLines}"), "python")
        XCTAssertEqual(language("js{1,3}"), "js")
        XCTAssertEqual(language("rust,ignore"), "rust")
        XCTAssertEqual(language("swift:Sources/App.swift"), "swift")
        XCTAssertEqual(language("src/main.py"), "py")
        XCTAssertEqual(language("12:20:app/page.tsx"), "tsx")
        XCTAssertEqual(language("c++"), "c++")
        XCTAssertEqual(language("objective-c"), "objective-c")
        XCTAssertEqual(language(""), "")
    }

    func testListItems() {
        // Two spaces at the end of a line break it there.
        XCTAssertEqual(items(MessageMarkdownView.parse("1. **Paris**  \n   The capital.\n   Large.").first),
                       ["0 1. **Paris**\nThe capital. Large."])
        // A heading as an item, and an item that has no words yet.
        XCTAssertEqual(items(MessageMarkdownView.parse("- ### Setup\n- one\n  - two\n-").first),
                       ["0 • **Setup**", "0 • one", "1 ◦ two", "0 • "])
        XCTAssertEqual(MarkdownPlainText.convert("- ### Setup\n1. # One"), "• Setup\n1. One")
        // A quote or a table right under an item is not its words.
        let quoted = MessageMarkdownView.parse("1. Save\n   > Note: keep a copy\n2. Quit")
        XCTAssertEqual(quoted.count, 3)
        XCTAssertEqual(quoted[1], .quote("Note: keep a copy"))
        let table = MessageMarkdownView.parse("- Sizes:\n  | a | b |\n  |---|---|\n  | 1 | 2 |")
        XCTAssertEqual(table.count, 2)
    }

    func testAnUnderlinedTitle() {
        XCTAssertEqual(MessageMarkdownView.parse("LocalMind\n=========\n\nAn app."),
                       [.heading(level: 1, text: "LocalMind"), .text("An app.")])
        XCTAssertEqual(MessageMarkdownView.parse("a == b\n\n===").count, 1)
    }

    func testLinksWithTheirAddressFurtherDown() {
        let answer = """
        See [the docs][1], the [Guide][] and [guide]. It is fast [2], says one [^a].

        `[1]` and [other](https://o.org) stay, as does arr[0].

        [1]: https://example.com/a_(b) "Docs"
        [Guide]: <https://example.com/guide>
        [2]: https://two.example
        [^a]: https://three.example
        [unused]: https://four.example
        """
        XCTAssertEqual(MessageMarkdownView.parse(answer), [.text("""
        See [the docs](https://example.com/a_%28b%29), the [Guide](https://example.com/guide) and \
        [guide](https://example.com/guide). It is fast \\[[2](https://two.example)\\], \
        says one \\[[a](https://three.example)\\].

        `[1]` and [other](https://o.org) stay, as does arr[0].

        [unused]: https://four.example
        """)])
        // Code is left alone, and a list of sources nothing refers to stays.
        let code = "```\n[1]\n[1]: https://a.org\n```"
        XCTAssertEqual(MessageMarkdownView.parse(code), [.code(language: "", code: "[1]\n[1]: https://a.org")])
        XCTAssertEqual(MessageMarkdownView.parse("[1]: https://a.org"), [.text("[1]: https://a.org")])
    }

    /// A small model can get stuck on one character, and the answer is parsed
    /// again as each piece of it arrives.
    func testARunOfBracketsIsReadQuickly() {
        let start = Date()
        for run in ["[", "!["] {
            let text = String(repeating: run, count: 20_000 / run.count)
            XCTAssertEqual(MarkdownPlainText.convert(text), text)
            XCTAssertEqual(MessageMarkdownView.parse(text).count, 1)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    /// Code under an item used to leave the next one a level above those
    /// after it.
    func testAListGoesOnAfterCodeInIt() {
        func levels(_ text: String) -> [Int] {
            MessageMarkdownView.parse(text).flatMap { block -> [Int] in
                if case .list(let items) = block { return items.map(\.level) }
                return []
            }
        }
        XCTAssertEqual(levels("1. Cython\n   - Install it:\n     ```bash\n     pip install cython\n     ```\n   - Write a file\n   - Build it\n\n2. PyPy"), [0, 1, 1, 1, 0])
        XCTAssertEqual(levels("1. The mean:\n\n    Where:\n    - n is the count"), [0, 1])
        XCTAssertEqual(levels("4. Plan it:\nIt might be:\n   - one\n   - two"), [0, 1, 1])
        XCTAssertEqual(levels("- a\n\nText.\n\n  - b\n  - c"), [0, 0, 0])
        XCTAssertEqual(levels("  - a\n  - b\n- c"), [0, 0, 0])
    }

    func testALineBetweenItemsIsDrawn() {
        let item = { (number: String) in MarkdownBlock.list([MarkdownListItem(level: 0, marker: number, text: "Step")]) }
        XCTAssertEqual(MessageMarkdownView.parse("1. Step\n   ---\n\n2. Step"), [item("1."), .rule, item("2.")])
    }

    func testTitlesUnderlinedWithDashes() {
        XCTAssertEqual(MessageMarkdownView.parse("**Code**\n--------\nIt runs."), [.heading(level: 2, text: "**Code**"), .text("It runs.")])
        XCTAssertEqual(MessageMarkdownView.parse("Usage\n-----"), [.heading(level: 2, text: "Usage")])
        XCTAssertEqual(MessageMarkdownView.parse("That was the first part of it.\n---\nNext."),
                       [.text("That was the first part of it."), .rule, .text("Next.")])
        XCTAssertEqual(MessageMarkdownView.parse("**Note** and **this**\n---"), [.text("**Note** and **this**"), .rule])
    }

    private func cells(_ row: String) -> [String] {
        guard case .table(let table)? = MessageMarkdownView.parse("| Code | Meaning |\n|---|---|\n" + row).first else { return [] }
        return table.rows.first ?? []
    }

    func testPipesInCodeInATable() {
        XCTAssertEqual(cells("| `a || b` | or |"), ["`a || b`", "or"])
        XCTAssertEqual(cells("| ``a`|`b`` | x |"), ["``a`|`b``", "x"])
        XCTAssertEqual(cells("| `a \\| b` | y |"), ["`a | b`", "y"])
        XCTAssertEqual(cells("| `a | b"), ["`a", "b"], "never closed: not code")
        XCTAssertEqual(MessageMarkdownView.parse("| `a|b` | c |\n|---|---|\n| 1 | 2 |").count, 1)
    }

    func testABlockOfMarkdownWithBlocksInIt() {
        let readme = MarkdownBlock.code(language: "markdown", code: "# Tool\n```bash\nls\n```\nmore")
        XCTAssertEqual(MessageMarkdownView.parse("```markdown\n# Tool\n```bash\nls\n```\nmore\n```\nAfter"), [readme, .text("After")])
        XCTAssertEqual(MessageMarkdownView.parse("```markdown\n# Tool\n```bash\nls\n```\nmore\n```\nAfter\n```sh\nx\n```"),
                       [readme, .text("After"), .code(language: "sh", code: "x")])
        // Closed first, then another.
        XCTAssertEqual(MessageMarkdownView.parse("```markdown\n# Tool\n```\n\n```bash\nls\n```\nAfter"),
                       [.code(language: "markdown", code: "# Tool"), .code(language: "bash", code: "ls"), .text("After")])
    }
}
