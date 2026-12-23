//
//  ScannedDocumentTests.swift
//  LocalMindTests
//
//  Which PDF pages get read by text recognition, and in which languages.
//

import AppKit
import PDFKit
import XCTest
@testable import LocalMind

final class ScannedDocumentTests: XCTestCase {

    func testRecognitionTriesTheUsersLanguagesFirst() {
        let supported = ["en-US", "fr-FR", "de-DE", "zh-Hans", "zh-Hant", "uk-UA"]
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["de-AT", "en-GB"], supported: supported), ["de-DE", "en-US"])
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["zh-Hant-TW"], supported: supported), ["zh-Hant", "en-US"])
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["fr"], supported: supported), ["fr-FR", "en-US"])
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["bg-BG"], supported: supported), ["en-US"], "one it can't read is left out")
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["de-DE"], supported: []), [])
        // Or read with another that shares its alphabet.
        let withRussian = supported + ["ru-RU"]
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["bg-BG", "en-BG"], supported: withRussian), ["ru-RU", "en-US"])
        // A Mac in English, in Bulgaria or Germany.
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["en-BG"], supported: withRussian), ["en-US", "ru-RU"])
        XCTAssertEqual(DocumentImporter.ocrLanguages(preferred: ["en-DE"], supported: withRussian), ["en-US", "de-DE"])
    }

    func testAScanInBulgarianIsReadInItsOwnLetters() throws {
        for preferred in [["bg-BG"], ["en-BG"]] {
            let text = DocumentImporter.ocrText(from: try picture(of: "Договор за наем на апартамент"), preferred: preferred) ?? ""
            XCTAssertTrue(text.contains("наем"), text)
            XCTAssertTrue(text.contains("апартамент"), text)
        }
        // English stays English beside it.
        let english = DocumentImporter.ocrText(from: try picture(of: "Rental contract for a house"), preferred: ["en-BG"])
        XCTAssertEqual(english, "Rental contract for a house")
    }

    private func picture(of text: String) throws -> CGImage {
        let size = NSSize(width: 900, height: 200)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (text as NSString).draw(
                at: NSPoint(x: 30, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]
            )
            return true
        }
        return try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testAPageWithOnlyAStampLooksScanned() {
        XCTAssertTrue(DocumentImporter.looksScanned(pageText: ""))
        XCTAssertTrue(DocumentImporter.looksScanned(pageText: "Scanned with CamScanner\n"))
        XCTAssertFalse(DocumentImporter.looksScanned(pageText: "This agreement is made between the parties named below."))
    }

    /// A typed cover used to be enough for the scanned pages to be skipped.
    func testAScannedPageBehindATypedOneIsRead() throws {
        let typed = "This cover page was typed, so its words are in the file."
        let document = try XCTUnwrap(PDFDocument(data: try mixedPDF(typed: typed, scanned: "INVOICE NUMBER 4821")))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(DocumentImporter.looksScanned(pageText: document.page(at: 1)?.string ?? ""))

        let text = try XCTUnwrap(DocumentImporter.pdfText(document))
        XCTAssertTrue(text.contains("cover page was typed"), text)
        XCTAssertTrue(text.contains("4821"), text)

        // Past the cap, a scan keeps whatever text it has.
        let capped = try XCTUnwrap(DocumentImporter.pdfText(document, maxOCRPages: 0))
        XCTAssertFalse(capped.contains("4821"))
    }

    /// Small print is drawn large enough to read, and a page made from a
    /// photo isn't drawn at four times the photo.
    func testAPageIsDrawnToSuitItsSize() {
        XCTAssertEqual(DocumentImporter.scanScale(longestSide: 792) * 792, 2600, accuracy: 1)
        XCTAssertEqual(DocumentImporter.scanScale(longestSide: 1754) * 1754, 3508, accuracy: 1)
        XCTAssertEqual(DocumentImporter.scanScale(longestSide: 4032) * 4032, 4000, accuracy: 1)
        XCTAssertEqual(DocumentImporter.scanScale(longestSide: 200), 4)
        XCTAssertEqual(DocumentImporter.scanScale(longestSide: 0), 1)
    }

    func testReadingAScanSaysHowFarItIsAndStopsWhenCalledOff() async throws {
        final class Heard: @unchecked Sendable {
            let lock = NSLock()
            var values: [Double] = []
            func add(_ value: Double) { lock.withLock { values.append(value) } }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try mixedPDF(typed: "This cover page was typed, so its words are in the file.", scanned: "INVOICE NUMBER 4821").write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let heard = Heard()
        let text = await DocumentImporter.extractTextInBackground(from: url) { heard.add($0) }
        XCTAssertTrue(text?.contains("4821") ?? false, text ?? "nothing")
        XCTAssertEqual(heard.values, [1])

        let task = Task { () -> String? in
            try? await Task.sleep(for: .seconds(30))
            return await DocumentImporter.extractTextInBackground(from: url)
        }
        task.cancel()
        let calledOff = await task.value
        XCTAssertNil(calledOff)
    }

    /// Two pages: `typed` as text, then `scanned` as a picture of text.
    private func mixedPDF(typed: String, scanned: String) throws -> Data {
        let size = CGSize(width: 612, height: 792)
        let picture = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1224, pixelsHigh: 1584, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        draw(in: try XCTUnwrap(NSGraphicsContext(bitmapImageRep: picture))) {
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 1224, height: 1584).fill()
            scanned.draw(at: NSPoint(x: 150, y: 900), withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
        }
        let image = try XCTUnwrap(picture.cgImage)

        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        draw(in: NSGraphicsContext(cgContext: pdf, flipped: false)) {
            typed.draw(at: NSPoint(x: 72, y: 600), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
        }
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: box)
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }

    private func draw(in context: NSGraphicsContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
