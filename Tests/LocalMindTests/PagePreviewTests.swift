//
//  PagePreviewTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class PagePreviewTests: XCTestCase {
    func testPagesAndDrawingsCanBePreviewed() {
        XCTAssertTrue(PageText.isPage("<div>Hi</div>", language: "html"))
        XCTAssertTrue(PageText.isPage("\n<!DOCTYPE html>\n<html></html>", language: ""))
        XCTAssertTrue(PageText.isPage("<svg viewBox='0 0 1 1'/>", language: "SVG"))
        XCTAssertTrue(PageText.isPage("<svg/>", language: "xml"))
        XCTAssertFalse(PageText.isPage("<note><to>Bo</to></note>", language: "xml"))
        XCTAssertFalse(PageText.isPage("let page = \"<html>\"", language: "swift"))
        XCTAssertFalse(PageText.isPage("just words", language: "html"))
    }

    func testADrawingIsPutInAPage() {
        let page = PageText.document(for: "<?xml version=\"1.0\"?>\n<svg><circle r=\"4\"/></svg>")
        XCTAssertTrue(page.contains("<body>\n<svg><circle r=\"4\"/></svg></body>"), page)
        XCTAssertFalse(page.contains("<?xml"))
        let html = "<html><body><svg></svg></body></html>"
        XCTAssertEqual(PageText.document(for: html), html)
    }

    func testAWindowIsNamedAfterThePage() {
        XCTAssertEqual(PageText.title(of: "<head><title>\n  Snake   Game </title></head>"), "Snake Game")
        XCTAssertEqual(PageText.title(of: "<p>Hi</p>"), "Preview")
    }

    func testThePartsAPageLoadsAreFound() {
        let page = """
        <script src="https://cdn.tailwindcss.com"></script>
        <link rel="stylesheet" href="//fonts.googleapis.com/css2?family=Inter">
        <a href="https://example.com/read">Read more</a>
        <svg xmlns="http://www.w3.org/2000/svg"></svg>
        <script type="importmap">{"imports": {"three": "https://unpkg.com/three@0.160/build/three.module.js"}}</script>
        <script type="module">import x from "https://esm.sh/x"; fetch('https://api.example.org/v1'); // see https://docs.example.net
        </script><style>body { background: url(https://cdn.tailwindcss.com/a.png) }</style>
        """
        XCTAssertEqual(PageText.sites(loadedBy: page), [
            "cdn.tailwindcss.com", "fonts.googleapis.com", "unpkg.com", "esm.sh", "api.example.org"
        ])
        XCTAssertEqual(PageText.sites(loadedBy: "<p>Nothing</p>"), [])
    }

    /// "index.html", "style.css" and "script.js" as three blocks: the page
    /// came up without the other two.
    func testAPageGetsTheStylesAndScriptsWrittenBesideIt() {
        let page = "<link rel=stylesheet href=\"css/Style.css\"><script src='script.js'></script><script src=\"https://cdn.x.com/lib.js\"></script>"
        let blocks: [MarkdownBlock] = [
            .text("Three files:"), .code(language: "html", code: page), .code(language: "css", code: "h1 {}"),
            .code(language: "JavaScript", code: "one()"), .code(language: "js", code: "two()"), .code(language: "sh", code: "open ."),
        ]
        XCTAssertEqual(PageText.files(for: page, in: blocks), ["style.css": "h1 {}", "script.js": "one()\n\ntwo()"])

        let two = "<script src=a.js></script><script src=\"a.js\"></script><script src=\"b.js\"></script>"
        XCTAssertEqual(PageText.files(for: two, in: blocks), ["a.js": "one()", "b.js": "two()"])
        XCTAssertEqual(PageText.files(for: "<p>Alone</p>", in: blocks), [:])
    }
}
