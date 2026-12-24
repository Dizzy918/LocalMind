//
//  DocumentPagesTests.swift
//  LocalMindTests
//
//  Which page of a PDF a passage is on, and where on it.
//

import XCTest
@testable import LocalMind

final class DocumentPagesTests: XCTestCase {

    private func numbers(_ marked: String) -> [(passage: String, page: Int)] {
        let (text, starts) = DocumentPages.taking(from: marked)
        let pieces = EmbeddingService.chunk(text)
        return Array(zip(pieces, DocumentPages.numbers(of: pieces, in: text, starts: starts) ?? []))
    }

    /// Pages of about three passages each, with the same line on top of all.
    private func book(pages: Int) -> String {
        (1...pages).map { page in
            "Terms and conditions\n" + (1...25).map { "Clause \(page).\($0) says what has to be done about matter \(page * 100 + $0)." }.joined(separator: "\n")
        }.joined(separator: "\n" + DocumentPages.mark)
    }

    func testEachPassageKnowsItsPage() {
        let found = numbers(book(pages: 12))
        XCTAssertGreaterThan(found.count, 24)
        for (passage, page) in found {
            // The page most of its clauses are from.
            let pages = passage.matches(of: #/Clause (\d+)\./#).compactMap { Int($0.1) }
            let most = Dictionary(grouping: pages, by: { $0 }).max { $0.value.count < $1.value.count }?.key ?? 0
            XCTAssertLessThanOrEqual(abs(most - page), pages.contains(page) ? 1 : 0, passage)
        }
        XCTAssertEqual(Set(found.map(\.page)), Set(1...12))
    }

    func testAnEmptyPageCounts() {
        let mark = DocumentPages.mark
        let found = numbers("Cover of the book\n\(mark)\n\(mark)\n\(mark)" + String(repeating: "The fourth page has this sentence on it. ", count: 30))
        XCTAssertEqual(found.first?.page, 1)
        XCTAssertEqual(Set(found.dropFirst().map(\.page)), [4])
        XCTAssertNil(DocumentPages.numbers(of: ["One"], in: "One", starts: []), "a text without pages has none")
    }

    /// Rebuilt without its file, a document keeps its pages.
    func testPagesOutliveARebuild() {
        let first = numbers(book(pages: 6))
        let again = numbers(DocumentPages.joining(first.map { ($0.passage, $0.page) }))
        XCTAssertEqual(again.last?.page, 6)
        for (passage, page) in again {
            let pages = Set(passage.matches(of: #/Clause (\d+)\./#).compactMap { Int($0.1) })
            XCTAssertTrue(pages.contains(page), "\(page): \(passage)")
        }
        XCTAssertEqual(DocumentPages.joining([("One", nil), ("Two", nil)]), "One\n\nTwo")
    }

    func testAWordBrokenOverTwoPagesIsJoinedAndThePageKept() {
        let cleaned = PDFTextCleanup.clean("The land-\n\(DocumentPages.mark)lord pays. The landlord agrees.")
        XCTAssertEqual(DocumentPages.taking(from: cleaned).text, "The landlord pays. The landlord agrees.")
        XCTAssertEqual(DocumentPages.taking(from: cleaned).starts, [12])
    }

    func testAPassageIsFoundOnThePageAsItWasWritten() throws {
        let page = "Lease\nThe con\u{FB01}gu-\nration of the \u{1F3E0} rooms may not be\nchanged without consent.\nPage 3"
        func marked(_ passage: String, on page: String) -> String? {
            DocumentPages.range(of: passage, onPage: page).map { (page as NSString).substring(with: $0.range) }
        }
        XCTAssertEqual(
            marked("The configuration of the \u{1F3E0} rooms may not be changed without consent.", on: page),
            "The con\u{FB01}gu-\nration of the \u{1F3E0} rooms may not be\nchanged without consent"
        )
        // One that runs over to the next page is marked on both.
        let passage = "changed without consent.\nPage 3\nThe landlord may refuse with a reason given in writing."
        XCTAssertEqual(marked(passage, on: page), "changed without consent.\nPage 3")
        XCTAssertEqual(DocumentPages.range(of: passage, onPage: page)?.isWhole, false)
        XCTAssertEqual(
            marked(passage, on: "The landlord may refuse with a reason given in writing. The tenant may ask again."),
            "The landlord may refuse with a reason given in writing"
        )
        XCTAssertNil(marked("Something else entirely, not written here at all.", on: page))
        XCTAssertNil(marked("Lease", on: page), "too little to go by")
        XCTAssertNil(marked("", on: ""))
    }

    func testAnAttachedFileSaysWhereItsPagesStart() {
        let mark = DocumentPages.mark
        XCTAssertEqual(DocumentPages.labelled("One\n\(mark)\n\(mark)Three\n", name: "a.pdf"), "[Page 1]\nOne\n\n[Page 3]\nThree")
        XCTAssertEqual(DocumentPages.labelled("One\n\n\(mark)Two", name: "Deck.PPTX"), "[Slide 1]\nOne\n\n[Slide 2]\nTwo")
        XCTAssertEqual(DocumentPages.labelled("Only one", name: "a.pdf"), "Only one")
        XCTAssertEqual(DocumentPages.word(for: "Talk.pptx — example.com"), "slide")
        XCTAssertEqual(DocumentPages.word(for: "Paper.pdf — example.com"), "page")
    }

    func testAPDFOnTheWebOpensAtThePageUsed() {
        func link(_ address: String, name: String, page: Int?) -> String? {
            let source = MessageSource(documentName: name, snippet: "x", webAddress: address, page: page)
            return CitedDocument.documents(in: [source]).first.flatMap { ConversationExport.webLink(of: $0) }
        }
        XCTAssertEqual(link("https://example.com/a.pdf", name: "a.pdf — example.com", page: 12), "https://example.com/a.pdf#page=12")
        XCTAssertEqual(link("https://example.com/a.pdf", name: "a.pdf — example.com", page: 1), "https://example.com/a.pdf")
        XCTAssertEqual(link("https://example.com/a.pptx", name: "a.pptx — example.com", page: 3), "https://example.com/a.pptx")
        XCTAssertEqual(link("https://example.com/tea", name: "Tea — example.com", page: nil), "https://example.com/tea")
        let slides = CitedDocument.documents(in: [MessageSource(documentName: "Deck.pptx", snippet: "a", page: 7)])
        XCTAssertEqual(slides.first?.label, "Deck.pptx, slide 7")
    }

    func testAnswersNameEachDocumentOnceWithItsPages() {
        let sources = [
            MessageSource(documentName: "Lease.pdf", snippet: "a", page: 12),
            MessageSource(documentName: "Notes.md", snippet: "b"),
            MessageSource(documentName: "Lease.pdf", snippet: "c", page: 3),
            MessageSource(documentName: "Lease.pdf", snippet: "d", page: 12),
        ]
        let documents = CitedDocument.documents(in: sources)
        XCTAssertEqual(documents.map(\.label), ["Lease.pdf, p. 3, 12", "Notes.md"])
        XCTAssertEqual(documents[0].passages.map(\.number), [1, 3, 4])
        XCTAssertEqual(documents[1].passages.map(\.number), [2])
    }

    func testTwoFilesWithOneNameAreTwoSources() {
        let first = UUID(), second = UUID()
        let documents = CitedDocument.documents(in: [first, second, first].map {
            MessageSource(documentName: "report.pdf", snippet: "a", documentID: $0)
        })
        XCTAssertEqual(documents.map { $0.passages.map(\.number) }, [[1, 3], [2]])
    }
}
