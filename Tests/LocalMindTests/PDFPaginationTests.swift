//
//  PDFPaginationTests.swift
//  LocalMindTests
//
//  The PDF export lays the chat out on paper-sized pages, breaking between
//  lines rather than through them.
//

import XCTest
import AppKit
import CoreGraphics
import PDFKit
@testable import LocalMind

final class PDFPaginationTests: XCTestCase {
    private typealias Span = PDFPagination.Span
    private let letter = CGSize(width: 612, height: 792)

    // MARK: - Breaks

    func testBreaksFallEveryPageWithNothingInTheWay() {
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 2500, pageHeight: 1000, spans: []),
                       [0, 1000, 2000, 2500])
    }

    func testBlankSpaceAfterTheLastLineGetsNoPage() {
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 1100, pageHeight: 1000, spans: [Span(top: 40, bottom: 60)]),
                       [0, 84])
    }

    func testALineABreakWouldCutMovesToTheNextPage() {
        let spans = [Span(top: 980, bottom: 1010), Span(top: 1900, bottom: 1920)]
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 2000, pageHeight: 1000, spans: spans),
                       [0, 980, 1944])
    }

    func testAPictureThatFitsOnAPageMovesWhole() {
        let spans = [Span(top: 700, bottom: 1500), Span(top: 2400, bottom: 2420)]
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 3000, pageHeight: 1000, spans: spans),
                       [0, 700, 1700, 2444])
    }

    func testAPictureTallerThanAPageIsCutWhereThePageEnds() {
        let spans = [Span(top: 500, bottom: 1800)]
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 2000, pageHeight: 1000, spans: spans),
                       [0, 1000, 1824])
    }

    func testOverlappingLinesAreKeptTogether() {
        // Two table cells side by side whose lines don't line up.
        let spans = [Span(top: 950, bottom: 990), Span(top: 980, bottom: 1020), Span(top: 1010, bottom: 1050)]
        XCTAssertEqual(PDFPagination.merged(spans), [Span(top: 950, bottom: 1050)])
        XCTAssertEqual(PDFPagination.breaks(contentHeight: 1500, pageHeight: 1000, spans: spans),
                       [0, 950, 1074])
    }

    func testLinesThatOnlyTouchCanBeBrokenBetween() {
        let spans = [Span(top: 0, bottom: 20), Span(top: 20, bottom: 40)]
        XCTAssertEqual(PDFPagination.merged(spans), spans)
    }

    // MARK: - Layout

    func testTheLayoutParsesFromTheScriptsJSON() {
        let json = #"{"width": 760, "height": 2000, "spans": [[10, 20.5], [30, 30], [1], [5, 2]]}"#
        XCTAssertEqual(PDFPagination.layout(fromJSON: json),
                       PDFPagination.Layout(width: 760, height: 2000, spans: [Span(top: 10, bottom: 20.5)]))
        XCTAssertNil(PDFPagination.layout(fromJSON: "not json"))
    }

    func testPageRectsCoverTheChatAtThePapersScale() {
        let layout = PDFPagination.Layout(width: 760, height: 3000, spans: [])
        let rects = PDFPagination.pageRects(for: layout, paperSize: letter)
        // 540 points between the margins for 760 pixels, so each sheet holds
        // 720 points' worth: about 1013 pixels.
        XCTAssertEqual(rects.count, 3)
        XCTAssertEqual(rects.first?.minY, 0)
        XCTAssertEqual(rects[0].height, 720 * 760 / 540, accuracy: 0.001)
        XCTAssertEqual(rects.last?.maxY ?? 0, 3000, accuracy: 0.001)
        XCTAssertTrue(rects.allSatisfy { $0.minX == 0 && $0.width == 760 })
        XCTAssertTrue(PDFPagination.pageRects(for: .init(width: 0, height: 0, spans: []), paperSize: letter).isEmpty)
    }

    // MARK: - Composing

    func testCapturesAreLaidOutOnPaperWithTheirLinks() throws {
        let link = try XCTUnwrap(URL(string: "https://example.com/a"))
        let captures = [capture(height: 1000, link: link), capture(height: 1000, link: nil), capture(height: 400, link: nil)]
        let pdf = try XCTUnwrap(PDFPagination.compose(captures, paperSize: letter))
        let document = try XCTUnwrap(PDFDocument(data: pdf))

        XCTAssertEqual(document.pageCount, 3)
        for index in 0..<document.pageCount {
            XCTAssertEqual(document.page(at: index)?.bounds(for: .mediaBox).size, letter)
        }
        let annotations = try XCTUnwrap(document.page(at: 0)?.annotations)
        XCTAssertEqual(annotations.compactMap { $0.url ?? ($0.action as? PDFActionURL)?.url }, [link])
        // 20 points below the capture's top, scaled by 540/760, below the top margin.
        XCTAssertEqual(try XCTUnwrap(annotations.first).bounds.maxY, 792 - 36 - 20 * 540 / 760, accuracy: 0.5)
        XCTAssertEqual(document.page(at: 1)?.annotations.count, 0)
    }

    func testNothingCapturedComposesToNothing() {
        XCTAssertNil(PDFPagination.compose([], paperSize: letter))
    }

    // MARK: - The export

    /// The real thing: a long chat rendered by WebKit comes out on several
    /// sheets of paper, each holding only its own text, every line once.
    @MainActor
    func testAnExportedChatIsPaginatedWithEachPagesOwnText() throws {
        let paragraphs = (1...120).map { number in
            "<p>Paragraph \(number): " + String(repeating: "lorem ipsum dolor sit amet ", count: 12) + "</p>"
        }
        let html = """
        <!DOCTYPE html><html><head><meta charset="utf-8"></head>
        <body style="max-width: 720px; margin: 40px auto; padding: 0 20px; line-height: 1.6; font-family: -apple-system">
        \(paragraphs.joined(separator: "\n"))
        </body></html>
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pagination-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }

        PDFExportCoordinator.export(html: html, to: url)
        let written = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: url.path) },
            object: nil)
        wait(for: [written], timeout: 60)

        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).size, NSPrintInfo.shared.paperSize)

        let pageTexts = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        XCTAssertTrue(pageTexts[0].contains("Paragraph 1:"))
        XCTAssertFalse(pageTexts[0].contains("Paragraph 120:"))
        XCTAssertTrue(pageTexts[pageTexts.count - 1].contains("Paragraph 120:"))
        for number in 1...120 {
            let pages = pageTexts.filter { $0.contains("Paragraph \(number):") }.count
            XCTAssertEqual(pages, 1, "Paragraph \(number) is on \(pages) pages")
        }
    }

    // MARK: - Helpers

    /// A one-page PDF standing in for one of WebKit's captures.
    private func capture(height: CGFloat, link: URL?) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 760, height: height)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 200, height: 40))
        if let link {
            context.setURL(link as CFURL, for: CGRect(x: 20, y: height - 40, width: 200, height: 20))
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
