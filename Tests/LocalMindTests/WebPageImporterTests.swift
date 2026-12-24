//
//  WebPageImporterTests.swift
//  LocalMindTests
//

import AppKit
import XCTest
@testable import LocalMind

final class WebPageImporterTests: XCTestCase {

    func testCodeKeepsItsIndentation() {
        let html = """
        <p>Try this:</p><pre class="py"><code><span class="line"><span>def</span> <span>f</span><span>(</span>x<span>):</span></span>
        <span class="line">    <span>if</span> x:</span>
        <span class="line">        <span>return</span> 1</span></code></pre><p>Then  run it.</p>
        """
        XCTAssertEqual(WebPageImporter.readableText(ofBody: html), """
        Try this:
        def f(x):
            if x:
                return 1
        Then run it.
        """)
    }

    func testSeveralAddressesAtOnce() {
        XCTAssertEqual(
            WebPageImporter.webAddresses(from: "example.com/a, https://example.org/b\nexample.com/a ")?.map(\.absoluteString),
            ["https://example.com/a", "https://example.org/b"]
        )
        XCTAssertEqual(WebPageImporter.webAddresses(from: "example.com")?.count, 1)
        XCTAssertEqual(WebPageImporter.webAddresses(from: "https://example.com/news/a,b-c")?.map(\.absoluteString), ["https://example.com/news/a,b-c"])
        XCTAssertNil(WebPageImporter.webAddresses(from: "example.com not-an-address"))
        XCTAssertNil(WebPageImporter.webAddresses(from: " , "))
    }

    func testWebAddressGainsHTTPSAndRefusesEverythingElse() {
        XCTAssertEqual(WebPageImporter.webAddress(from: " example.com/post \n")?.absoluteString, "https://example.com/post")
        XCTAssertEqual(WebPageImporter.webAddress(from: "http://blog.example.org")?.absoluteString, "http://blog.example.org")
        XCTAssertEqual(WebPageImporter.webAddress(from: "localhost:8080/notes")?.host, "localhost")
        XCTAssertEqual(WebPageImporter.webAddress(from: "localhost:8080/notes")?.scheme, "http")
        XCTAssertEqual(WebPageImporter.webAddress(from: "192.168.1.20/wiki")?.scheme, "http")
        XCTAssertEqual(WebPageImporter.webAddress(from: "nas.local")?.scheme, "http")
        XCTAssertEqual(WebPageImporter.webAddress(from: "8.8.8.8")?.scheme, "https")
        XCTAssertNil(WebPageImporter.webAddress(from: "ana@example.com"))
        XCTAssertNil(WebPageImporter.webAddress(from: ""))
        XCTAssertNil(WebPageImporter.webAddress(from: "two words"))
        XCTAssertNil(WebPageImporter.webAddress(from: "notes"))
        XCTAssertNil(WebPageImporter.webAddress(from: "ftp://example.com/file"))
        XCTAssertNil(WebPageImporter.webAddress(from: "file:///etc/hosts"))
    }

    func testPageTextKeepsTheArticleAndDropsTheSiteAroundIt() {
        let html = """
        <!doctype html><html><head><title>Ignored | Site</title>
        <meta content="Bread at Home" property="og:title"><script>var x = "<p>no</p>";</script><style>p{}</style></head>
        <body><header><a href="/">Home</a></header><nav><ul><li>Menu</li></ul></nav>
        <main><h1>Bread at Home</h1><p>Flour, water &amp; salt.<br>Knead it.</p><aside>Ad</aside>
        <ul><li>Rest</li><li>Bake</li></ul><footer>Share this</footer></main>
        <footer>© Site</footer></body></html>
        """
        let page = WebPageImporter.pageText(html: html)
        XCTAssertEqual(page.title, "Bread at Home")
        XCTAssertEqual(page.text, "Bread at Home\nFlour, water & salt.\nKnead it.\nRest\nBake")
    }

    func testPageWithoutMainLosesItsHeadHeaderAndFooter() {
        let html = "<html><head><title>Plain &amp; Simple</title></head><body><header>Logo</header><div>Hello <b>world</b></div><footer>bye</footer></body></html>"
        let page = WebPageImporter.pageText(html: html)
        XCTAssertEqual(page.title, "Plain & Simple")
        XCTAssertEqual(page.text, "Hello world")
    }

    func testParagraphsWithoutClosingTagsStayApart() {
        let page = WebPageImporter.pageText(html: "<body><p>One<p>Two<ul><li>Three<li>Four</ul></body>")
        XCTAssertEqual(page.text, "One\nTwo\nThree\nFour")
    }

    func testFormattingAndLinksDontSplitWords() {
        let html = "<body><p>Drink <b>H</b><sub>2</sub>O, see <a href=\"/w\">water</a>, or call <code>drink()</code>.</p><p><a href=\"/a\">Swift</a><a href=\"/b\">macOS</a></p></body>"
        XCTAssertEqual(WebPageImporter.pageText(html: html).text, "Drink H2O, see water, or call drink().\nSwift macOS")
    }

    func testTableCellsAreKeptApart() {
        let html = """
        <body><table>
          <tr><th>Plan</th><th>Price</th></tr>
          <tr><td>Basic</td>
              <td>Free</td></tr>
        </table></body>
        """
        XCTAssertEqual(WebPageImporter.pageText(html: html).text, "Plan | Price\nBasic | Free")
    }

    func testTablesOfFiguresHaveTheirTotals() throws {
        let html = """
        <p>What we paid.</p><table><tr><th>Item</th><th>Cost</th></tr><tr><td>Rent<br>(May)</td><td>900</td></tr>
        <tr><td>Power</td><td>60.50</td></tr><tr><td>Water</td><td>20</td></tr></table>
        <table><tr><th>Name</th><th>Role</th></tr><tr><td>Ana</td><td>Owner</td></tr></table><p>That's all.</p>
        """
        let text = try XCTUnwrap(WebPageImporter.pageText(html: html).text)
        XCTAssertTrue(text.hasPrefix("What we paid.\n"), text)
        XCTAssertTrue(text.contains("Item | Cost\nRent (May) | 900\nPower | 60.5"), text)
        XCTAssertTrue(text.contains("Cost: total 980.5"), text)
        XCTAssertTrue(text.contains("Water | 20\n\n"), text)
        XCTAssertTrue(text.hasSuffix("Name | Role\nAna | Owner\n\nThat's all."), text)
        XCTAssertFalse(text.contains(WebTables.end), text)
    }

    func testLinesWrappedInTheSourceAreJoinedButCodeKeepsItsLines() {
        let html = "<body><p>One sentence\n    over two lines.</p>\n<pre>let a = 1\nlet b = 2</pre></body>"
        XCTAssertEqual(WebPageImporter.pageText(html: html).text, "One sentence over two lines.\nlet a = 1\nlet b = 2")
    }

    func testHTMLResponseIsNamedAfterItsTitleAndSite() throws {
        let url = URL(string: "https://www.example.com/recipes/bread")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=windows-1252"])!
        let data = try XCTUnwrap("<html><head><title>Caf\u{E9} bread</title></head><body><p>Crusty.</p></body></html>".data(using: .windowsCP1252))
        let page = try WebPageImporter.page(from: data, response: response, requestedURL: url)
        XCTAssertEqual(page, WebPageImporter.Page(name: "Café bread — example.com", text: "Crusty."))
    }

    func testTheCharsetAPageDeclaresIsHonoured() throws {
        var data = Data("<html><head><meta charset=\"shift_jis\"></head><body><p>".utf8)
        data += try XCTUnwrap("日本語".data(using: .shiftJIS))
        data += Data("</p></body></html>".utf8)
        XCTAssertTrue(WebPageImporter.decodedText(data, declaredEncoding: nil).contains("日本語"))
    }

    func testFilesFromTheWebGoThroughTheDocumentImporter() throws {
        let url = URL(string: "https://example.com/data/expenses")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/csv"])!
        let page = try WebPageImporter.page(from: Data("Item,Cost\nRent,1200\n".utf8), response: response, requestedURL: url)
        XCTAssertEqual(page.name, "expenses — example.com")
        XCTAssertEqual(page.text, "## Table: expenses\nItem | Cost\nRent | 1200")
    }

    /// A paper read from its link had no page numbers, and one from a file did.
    func testAPDFFromTheWebKeepsItsPages() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try XCTUnwrap(CGDataConsumer(data: data).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        for text in ["The first page is about tea and how it was brought to Europe.", "The second page is about coffee and where it is grown."] {
            pdf.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
            pdf.textPosition = CGPoint(x: 40, y: 700)
            CTLineDraw(line, pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let url = URL(string: "https://example.com/pdf/2401.01234")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/pdf"])!
        let page = try WebPageImporter.page(from: data as Data, response: response, requestedURL: url)
        XCTAssertEqual(page.text.components(separatedBy: DocumentPages.mark).count, 2)
        XCTAssertTrue(page.labelledText.contains("[Page 2]\nThe second page is about coffee"), page.labelledText)
    }

    /// The readings above Japanese words, and spans inside a word.
    func testReadingsAreLeftOutAndSpansDontCutWords() {
        XCTAssertEqual(WebPageImporter.readableText(ofBody: "<p><ruby>智<rp>(</rp><rt>ち</rt><rp>)</rp></ruby>に<ruby>働<rt>はたら</ruby>けば</p>"), "智に働けば")
        XCTAssertEqual(WebPageImporter.readableText(ofBody: "<p><span class=\"cap\">L</span>es vins du XVI<span>e</span> s.</p>"), "Les vins du XVIe s.")
        XCTAssertEqual(WebPageImporter.readableText(ofBody: "<p>Read more<span class=\"sr\">about tea</span><span>Price</span><span>10</span></p>"), "Read more about tea Price 10")
    }

    func testFailuresSayWhatHappened() {
        let url = URL(string: "https://example.com/gone")!
        let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        XCTAssertThrowsError(try WebPageImporter.page(from: Data(), response: missing, requestedURL: url)) {
            XCTAssertEqual($0 as? WebPageImporter.ImportError, .httpStatus(404))
        }
        let video = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])!
        XCTAssertThrowsError(try WebPageImporter.page(from: Data([0, 1]), response: video, requestedURL: url)) {
            XCTAssertEqual($0 as? WebPageImporter.ImportError, .unreadable("video/mp4"))
        }
        let scripted = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        let shell = Data("<html><body><div id=\"root\"></div><script>render()</script></body></html>".utf8)
        XCTAssertThrowsError(try WebPageImporter.page(from: shell, response: scripted, requestedURL: url)) {
            XCTAssertEqual($0 as? WebPageImporter.ImportError, .empty)
        }
    }
}

/// Serves canned responses by path, so downloads can be tested offline.
nonisolated final class StubWebProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        var headers = ["Content-Type": "text/html; charset=utf-8"]
        var status = 200
        var chunks: [Data] = []
        switch url.path {
        case "/missing":
            status = 404
            chunks = [Data("<html>gone</html>".utf8)]
        case "/declared-huge":
            headers["Content-Length"] = String(WebPageImporter.maxBytes + 1)
            chunks = [Data("<html></html>".utf8)]
        case "/streamed-huge":
            headers["Content-Type"] = "text/plain"
            let megabyte = Data(repeating: 0x61, count: 1_000_000)
            chunks = Array(repeating: megabyte, count: WebPageImporter.maxBytes / 1_000_000 + 2)
        default:
            chunks = [Data("<html><head><title>Notes</title></head><body><p>Hello from the stub.</p></body></html>".utf8)]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks { client.urlProtocol(self, didLoad: chunk) }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class WebPageDownloadTests: XCTestCase {
    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubWebProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func importError(fetching path: String) async -> WebPageImporter.ImportError? {
        do {
            _ = try await WebPageImporter.fetch(URL(string: "https://stub.example\(path)")!, session: stubSession())
            return nil
        } catch {
            return error as? WebPageImporter.ImportError
        }
    }

    func testPageIsDownloadedAndRead() async throws {
        let page = try await WebPageImporter.fetch(URL(string: "https://stub.example/page")!, session: stubSession())
        XCTAssertTrue(page.text.contains("Hello from the stub."))
        XCTAssertTrue(page.name.hasPrefix("Notes"))
    }

    func testErrorStatusIsReported() async {
        let error = await importError(fetching: "/missing")
        XCTAssertEqual(error, .httpStatus(404))
    }

    func testDeclaredOversizeIsRefusedBeforeDownloading() async {
        let error = await importError(fetching: "/declared-huge")
        XCTAssertEqual(error, .tooLarge)
    }

    func testOversizeWithoutLengthStopsAtTheLimit() async {
        let error = await importError(fetching: "/streamed-huge")
        XCTAssertEqual(error, .tooLarge)
    }
}
