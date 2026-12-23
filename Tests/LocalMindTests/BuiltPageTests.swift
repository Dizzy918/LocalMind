//
//  BuiltPageTests.swift
//  LocalMindTests
//

import WebKit
import XCTest
@testable import LocalMind

@MainActor
final class BuiltPageTests: XCTestCase {
    private static let story = String(repeating: "The ferry runs again from the old harbour. ", count: 8)

    /// The words come half a second after the page.
    private static let page = """
    <!DOCTYPE html><html><head><title>Harbour</title></head><body><div id="app">Loading</div><script>
    setTimeout(() => { document.getElementById("app").innerHTML = "<main><h1>News</h1><p>\(story)</p></main>"; }, 700);
    </script></body></html>
    """

    func testAPageBuiltByScriptsIsReadOnceItIsThere() async throws {
        let page = try await BuiltPage.read(host: "news.example") { $0.loadHTMLString(Self.page, baseURL: nil) }
        XCTAssertEqual(page.name, "Harbour — news.example")
        XCTAssertTrue(page.text.hasPrefix("News"), page.text)
        XCTAssertTrue(page.text.contains("The ferry runs again"), page.text)
        XCTAssertFalse(page.text.contains("Loading"))
    }

    func testWhichPagesMayHaveMoreToShow() throws {
        func isMostlyScripts(_ html: String) throws -> Bool {
            let url = try XCTUnwrap(URL(string: "https://news.example/today"))
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"]
            ))
            return try WebPageImporter.page(from: Data(html.utf8), response: response, requestedURL: url).isMostlyScripts
        }
        XCTAssertTrue(try isMostlyScripts(Self.page))
        XCTAssertFalse(try isMostlyScripts("<html><body><p>A short page.</p></body></html>"))
        XCTAssertFalse(try isMostlyScripts("<html><script></script><body><p>\(Self.story)</p></body></html>"))
    }
}
