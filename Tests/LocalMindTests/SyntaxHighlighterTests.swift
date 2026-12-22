//
//  SyntaxHighlighterTests.swift
//  LocalMindTests
//
//  Code blocks colour keywords, strings, comments and numbers.
//

import XCTest
import SwiftUI
@testable import LocalMind

final class SyntaxHighlighterTests: XCTestCase {
    /// The highlighted stretches as "kind:text", in order.
    private func spans(_ code: String, _ language: String) -> [String] {
        let characters = Array(code)
        return SyntaxHighlighter.tokens(in: code, language: language).map { token in
            "\(token.kind):\(String(characters[token.range]))"
        }
    }

    func testSwiftKeywordsStringsAndComments() {
        XCTAssertEqual(spans("let name = \"Ada\" // greet", "swift"),
                       ["keyword:let", "string:\"Ada\"", "comment:// greet"])
    }

    func testAttributesAndDirectivesCountAsKeywords() {
        XCTAssertEqual(spans("@State private var count = 0\n#if DEBUG", "swift"),
                       ["keyword:@State", "keyword:private", "keyword:var", "number:0", "keyword:#if"])
    }

    func testPythonTripleQuotedStringsRunAcrossLines() {
        let code = "def f(x):\n    \"\"\"Doc\n    string\"\"\"\n    return x + 1  # one"
        XCTAssertEqual(spans(code, "python"),
                       ["keyword:def", "string:\"\"\"Doc\n    string\"\"\"", "keyword:return", "number:1", "comment:# one"])
    }

    /// Each of these had one quote taken for the start of a string, and the
    /// rest of the line, or of the block, coloured as one.
    func testQuotesThatOpenNoString() {
        XCTAssertEqual(spans(#"s.replace(/["']/g, "") / 2 / n"#, "js"), [#"string:/["']/g"#, #"string:"""#, "number:2"])
        XCTAssertEqual(spans("return /[/]'/.test(a)", "ts"), ["keyword:return", "string:/[/]'/"])
        XCTAssertEqual(spans(##"match c { '"' => 1, '\'' => 2, _ => f::<'a>() }"##, "rust"),
                       ["keyword:match", #"string:'"'"#, "number:1", #"string:'\''"#, "number:2"])
        XCTAssertEqual(spans(#"cd "C:\Temp\" # go"#, "powershell"), [#"string:"C:\Temp\""#, "comment:# go"])
        XCTAssertEqual(spans(#"tr '\' / # swap"#, "bash"), [#"string:'\'"#, "comment:# swap"])
        XCTAssertEqual(spans("--[[ don't\nprint ]] local x", "lua"), ["comment:--[[ don't\nprint ]]", "keyword:local"])
    }

    func testStringsThatRunAcrossLines() {
        XCTAssertEqual(spans("awk '\n  { print }\n' file | if", "bash"), ["string:'\n  { print }\n'", "keyword:if"])
        XCTAssertEqual(spans("var s = \"\"\"\n  it's\n  \"\"\";", "java"), ["keyword:var", "string:\"\"\"\n  it's\n  \"\"\""])
        // One that never closes doesn't take what follows.
        XCTAssertEqual(spans("echo 'oops\nif", "bash"), ["string:'oops", "keyword:if"])
    }

    func testADiffColoursItsLines() {
        XCTAssertEqual(spans("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same\n+", "diff"),
                       ["comment:--- a/x", "comment:+++ b/x", "keyword:@@ -1 +1 @@", "removed:-old", "added:+new", "added:+"])
    }

    func testAnUnclosedQuoteStopsAtTheEndOfItsLine() {
        XCTAssertEqual(spans("const s = \"abc\nlet t = 1", "js"),
                       ["keyword:const", "string:\"abc", "keyword:let", "number:1"])
    }

    func testEscapedQuotesAndTemplateLiterals() {
        XCTAssertEqual(spans("const s = \"a\\\"b\" + `x\ny`", "typescript"),
                       ["keyword:const", "string:\"a\\\"b\"", "string:`x\ny`"])
    }

    func testAShellsHashExpansionsAreNotComments() {
        XCTAssertEqual(spans("while [ $# -gt 0 ]; do shift; done # args", "bash"),
                       ["keyword:while", "number:0", "keyword:do", "keyword:done", "comment:# args"])
        XCTAssertEqual(spans("local n=${#list} f=${path##*/}", "zsh"), ["keyword:local"])
    }

    func testAnApostropheInsideAWordIsNotAString() {
        XCTAssertEqual(spans("if [ \"$x\" ]; then echo don't; fi", "bash"),
                       ["keyword:if", "string:\"$x\"", "keyword:then", "keyword:fi"])
        // A Rust lifetime isn't a character literal either.
        XCTAssertEqual(spans("fn f<'a>(x: &'a str) {} /* c */", "rust"),
                       ["keyword:fn", "comment:/* c */"])
    }

    func testSQLKeywordsIgnoreCase() {
        XCTAssertEqual(spans("SELECT name FROM users WHERE id = 42 -- first", "sql"),
                       ["keyword:SELECT", "keyword:FROM", "keyword:WHERE", "number:42", "comment:-- first"])
    }

    func testMarkupTagNamesAndComments() {
        XCTAssertEqual(spans("<div class=\"a\"><!-- note --></div>", "html"),
                       ["keyword:div", "string:\"a\"", "comment:<!-- note -->", "keyword:div"])
    }

    func testNumbersButNotDigitsInsideNames() {
        XCTAssertEqual(spans("x1 = 3.14 + 1_000 + 0xFF", "py"),
                       ["number:3.14", "number:1_000", "number:0xFF"])
    }

    func testAHashInsideAWordIsNotAComment() {
        XCTAssertEqual(spans("lang: C# # yes", "yaml"), ["comment:# yes"])
    }

    func testAWebAddressInAStylesheetIsNotAComment() {
        XCTAssertEqual(spans("a { b: url(https://x.example/i) } /* c */", "css"), ["comment:/* c */"])
        XCTAssertEqual(spans("b: url(https://x.example/i); // c", "scss"), ["comment:// c"])
    }

    func testConfigurationAndScriptLanguagesAreColoured() {
        XCTAssertEqual(spans("FROM swift AS build # base", "dockerfile"), ["keyword:FROM", "keyword:AS", "comment:# base"])
        XCTAssertEqual(spans("If ($a) { } <# b\nc #>", "powershell"), ["keyword:If", "comment:<# b\nc #>"])
        XCTAssertEqual(spans("x <- NULL", "r"), ["keyword:NULL"])
    }

    func testUnknownLanguagesAreLeftPlain() {
        XCTAssertTrue(SyntaxHighlighter.tokens(in: "let x = 1", language: "").isEmpty)
        XCTAssertTrue(SyntaxHighlighter.tokens(in: "let x = 1", language: "klingon").isEmpty)
        XCTAssertNotNil(SyntaxHighlighter.grammar(for: " Swift "))
    }

    func testExportsColourCodeWithEscapedSpans() {
        XCTAssertEqual(MarkdownHTML.highlighted("if a < 2 { return \"<b>\" }", language: "swift"),
                       #"<span class="hl-k">if</span> a &lt; <span class="hl-n">2</span> { "#
                       + #"<span class="hl-k">return</span> <span class="hl-s">&quot;&lt;b&gt;&quot;</span> }"#)
        XCTAssertEqual(MarkdownHTML.highlighted("<b>", language: "text"), "&lt;b&gt;")
    }

    @MainActor
    func testTheColouredTextIsTheCodeUnchanged() {
        let code = "func greet() -> String {\n    return \"hi\" // 👋\n}"
        let highlighted = CodeBlockView.highlighted(code, language: "swift")
        XCTAssertEqual(String(highlighted.characters), code)
        XCTAssertGreaterThan(highlighted.runs.count, 1)
        XCTAssertEqual(String(CodeBlockView.highlighted(code, language: "").characters), code)
    }

    func testACodeBlockIsSavedUnderANameForItsLanguage() {
        XCTAssertEqual(CodeBlockView.suggestedFileName(for: "Python"), "code.py")
        XCTAssertEqual(CodeBlockView.suggestedFileName(for: "c++"), "code.cpp")
        XCTAssertEqual(CodeBlockView.suggestedFileName(for: "dockerfile"), "Dockerfile")
        XCTAssertEqual(CodeBlockView.suggestedFileName(for: ""), "code.txt")
        XCTAssertEqual(CodeBlockView.suggestedFileName(for: "brainfreeze"), "code.txt")
    }
}
