//
//  DocumentPageWindowTests.swift
//  LocalMindTests
//
//  A PDF read with its pages, and a passage found on them again.
//

import AppKit
import PDFKit
import XCTest
@testable import LocalMind

final class DocumentPageWindowTests: XCTestCase {

    private func pdf(_ pages: [String]) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for page in pages {
            pdf.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
            page.draw(in: NSRect(x: 72, y: 72, width: 468, height: 648), withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
            NSGraphicsContext.restoreGraphicsState()
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return data as Data
    }

    private let pages = [
        "Lease agreement between the owner of the house and the people who live in it from the first of May.",
        "The rent is nine hundred euros a month. It is paid by the third day of each month to the account named above.",
        "",
        "Pets are welcome in the house and in the garden. A dog is kept on a lead in the shared hallway and on the stairs.",
    ]

    func testAPDFIsReadWithItsPages() throws {
        let document = try XCTUnwrap(PDFDocument(data: pdf(pages)))
        let marked = try XCTUnwrap(DocumentImporter.pdfText(document, maxOCRPages: 0, keepingPages: true))
        XCTAssertEqual(marked.components(separatedBy: DocumentPages.mark).count, 4)
        XCTAssertTrue(marked.components(separatedBy: DocumentPages.mark)[3].contains("Pets are welcome"))
        // An attached file goes to the model without the marks.
        let plain = try XCTUnwrap(DocumentImporter.pdfText(document, maxOCRPages: 0))
        XCTAssertFalse(plain.contains(DocumentPages.mark))
    }

    @MainActor
    func testAPassageIsMarkedOnItsPage() throws {
        let document = try XCTUnwrap(PDFDocument(data: pdf(pages)))
        let rent = DocumentPageWindow.places(of: "It is paid by the third day of each month to the account named above.", near: 2, in: document)
        XCTAssertEqual(rent.map(\.page).map(document.index(for:)), [1])
        // Over two pages, and past the last one.
        let both = DocumentPageWindow.places(of: pages[0] + "\n" + pages[1], near: 1, in: document)
        XCTAssertEqual(both.map(\.page).map(document.index(for:)), [0, 1])
        XCTAssertTrue(DocumentPageWindow.places(of: pages[3], near: 40, in: document).isEmpty)
    }

    /// Two sentences in the middle of a full page were marked as all of it.
    @MainActor
    func testOnlyThePassageIsMarked() throws {
        let clauses = (1...30).map { "Clause \($0). The parties agree on matter \(100 + $0) in writing." }
        let document = try XCTUnwrap(PDFDocument(data: pdf([clauses.joined(separator: "\n")])))
        let place = try XCTUnwrap(DocumentPageWindow.places(of: clauses[14...15].joined(separator: " "), near: 1, in: document).first)
        XCTAssertEqual(place.lines.count, 2)
        for (line, clause) in zip(place.lines, clauses[14...15]) {
            let words = place.page.selection(for: line)?.string ?? ""
            // Marked by its letters, so perhaps without the last full stop.
            XCTAssertEqual(words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)), String(clause.dropLast()))
            XCTAssertLessThan(line.height, 30)
        }
    }

    @MainActor
    func testASourceSaysWhichPageItIsOn() async throws {
        try XCTSkipUnless(EmbeddingService.isAvailable, "no on-device embeddings — skipping")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pages-\(UUID().uuidString).pdf")
        try pdf(pages).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let extracted = await DocumentImporter.extractTextInBackground(from: file, keepingPages: true)
        let text = try XCTUnwrap(extracted)
        let store = KnowledgeBaseStore.shared
        // Enough words for each page to be a passage of its own.
        let long = text.components(separatedBy: DocumentPages.mark)
            .map { String(repeating: $0 + " ", count: 6) }.joined(separator: DocumentPages.mark)
        let indexed = await store.addDocument(name: "pages-lease.pdf", text: long, addedFrom: file.path)
        try XCTSkipIf(indexed == 0, "document produced no vectors — skipping")
        defer { store.documents.filter { $0.name == "pages-lease.pdf" }.forEach(store.removeDocument) }

        let hits = await store.retrieve("is a dog allowed in the hallway", topK: 10, threshold: 0)
        let source = try XCTUnwrap(hits.first { $0.documentName == "pages-lease.pdf" }).source
        XCTAssertEqual(source.page, 4)
        XCTAssertTrue(source.passage?.contains("kept on a lead") ?? false)
        XCTAssertEqual(store.document(for: source)?.file, file)
        XCTAssertFalse(store.text(of: try XCTUnwrap(store.document(for: source))).contains(DocumentPages.mark))
    }
}
