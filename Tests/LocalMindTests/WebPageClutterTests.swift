//
//  WebPageClutterTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class WebPageClutterTests: XCTestCase {
    private let story = "<p>" + String(repeating: "The harbour froze over for the first time in forty years. ", count: 6) + "</p>"

    private func text(_ html: String) -> String {
        WebPageImporter.pageText(html: "<html><body>\(html)</body></html>").text ?? ""
    }

    func testWhatStandsAroundTheTextIsLeftOut() {
        let page = text("""
        <div class="site-menu"><ul><li><a href="/">Home</a></li></ul><div>More</div></div>
        <div id="storyBody">\(story)
        <div class="share-buttons">Tweet</div>
        <div role="complementary">Weather</div>
        <span hidden>Loading</span><div style="display: none">Old price</div>
        </div>
        <section class="relatedStories"><h2>Read next</h2></section>
        """)
        XCTAssertTrue(page.contains("The harbour froze"))
        for clutter in ["Home", "More", "Tweet", "Weather", "Loading", "Old price", "Read next"] {
            XCTAssertFalse(page.contains(clutter), clutter)
        }
    }

    func testNamesThatMisleadKeepTheText() {
        // Around everything, or an id made up of letters and digits.
        XCTAssertTrue(text("<div class=\"has-sidebar\">\(story)</div>").contains("The harbour"))
        XCTAssertTrue(text("<div class=\"promo\">\(story)</div>").contains("The harbour"))
        XCTAssertTrue(text("\(story)<p id=\"e1ad\">A short line.</p>").contains("A short line."))
        // A restaurant's menu is what its page is for.
        XCTAssertTrue(text("<h1>Bistro</h1><div class=\"menu\"><div>Onion soup, 8</div><div>Sole, 24</div></div>").contains("Onion soup"))
        // Comments are what a forum is for.
        XCTAssertTrue(text("\(story)<div class=\"comments\"><div>Same here.</div></div>").contains("Same here."))
        // Never closed.
        XCTAssertTrue(text("<div class=\"ad\"><br>\(story)").contains("The harbour"))
    }

    func testFormulasBehindPicturesStay() {
        XCTAssertTrue(text("\(story)<span style=\"display: none\"><math><mi>x</mi></math></span>").contains("x"))
    }

    func testAnArticleThatIsOnlyATeaser() {
        let page = text("<div>\(story)</div><article><h3>Another story</h3></article>")
        XCTAssertTrue(page.contains("The harbour froze"))
    }

    func testABracketInsideAnAttribute() {
        XCTAssertEqual(text("<div data-video='{\"embed\": \"<iframe src=x>\", \"id\": 7}'>Watch</div><p>After</p>"), "Watch\nAfter")
    }
}
