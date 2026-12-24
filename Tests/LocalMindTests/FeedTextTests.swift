//
//  FeedTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class FeedTextTests: XCTestCase {
    func testAnRSSFeedIsItsEntries() throws {
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>
        <title>Harbour News</title><link>https://news.example</link><description>All of it</description>
        <image><title>Logo</title><url>https://news.example/a.png</url></image>
        <item><title>Ferry &amp; bridge reopen</title><link>https://news.example/1?a=1&amp;b=2</link>
        <pubDate>Tue, 22 Dec 2026 08:00:00 GMT</pubDate>
        <description><![CDATA[<p>The <b>ferry</b> runs again.</p><p>So does the bridge.</p>]]></description></item>
        <item><title>Snow</title><description>Snow</description><link>https://news.example/2?utm_source=rss&amp;at_medium=RSS</link></item>
        <item><guid>3</guid></item>
        </channel></rss>
        """
        let read = try XCTUnwrap(FeedText.read(Data(feed.utf8)))
        XCTAssertEqual(read.title, "Harbour News")
        XCTAssertEqual(read.text, """
        Ferry & bridge reopen
        Tue, 22 Dec 2026 08:00:00 GMT
        https://news.example/1?a=1&b=2
        The ferry runs again. So does the bridge.

        Snow
        https://news.example/2
        """)
    }

    func testAnAtomFeedIsItsEntries() throws {
        let feed = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Releases</title>
        <link rel="self" href="https://a.example/feed"/>
        <entry><title>v2</title><link rel="replies" href="https://a.example/2/comments"/>
        <link href="https://a.example/2"/><updated>2026-12-22T08:00:00Z</updated><published>2026-12-21T08:00:00Z</published>
        <author><name>Ana</name></author>
        <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Faster.</p><p>Smaller.</p></div></content></entry>
        </feed>
        """
        let read = try XCTUnwrap(FeedText.read(Data(feed.utf8)))
        XCTAssertEqual(read.title, "Releases")
        XCTAssertEqual(read.text, "v2\n2026-12-21T08:00:00Z\nhttps://a.example/2\nFaster. Smaller.")
    }

    func testALongFeedIsCutToTheNewest() throws {
        let words = String(repeating: "word ", count: 200)
        let items = (1...60).map { "<item><title>Story \($0)</title><description>\(words)</description></item>" }.joined()
        let read = try XCTUnwrap(FeedText.read(Data("<rss><channel>\(items)</channel></rss>".utf8)))
        XCTAssertTrue(read.text.contains("Story \(FeedText.entryLimit)\n"))
        XCTAssertFalse(read.text.contains("Story \(FeedText.entryLimit + 1)"))
        XCTAssertLessThan(read.text.count, FeedText.entryLimit * (FeedText.summaryLimit + 20))
    }

    func testWhatIsNoFeed() {
        for text in ["<html><body>feed</body></html>", "<feedback><entry><title>a</title></entry></feedback>", "", "<rss><channel/></rss>"] {
            XCTAssertNil(FeedText.read(Data(text.utf8)), text)
        }
    }

    func testAFeedFromTheWebIsNamedAfterItsSite() throws {
        let url = try XCTUnwrap(URL(string: "https://www.news.example/feed.xml"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/rss+xml"]
        ))
        let page = try WebPageImporter.page(
            from: Data("<rss><channel><title>News</title><item><title>Snow</title></item></channel></rss>".utf8),
            response: response, requestedURL: url
        )
        XCTAssertEqual(page.name, "News — news.example")
        XCTAssertEqual(page.text, "Snow")
    }
}
