//
//  OlderDocumentsTests.swift
//  LocalMindTests
//
//  Files from before .docx, Safari's web archives and scans of many pages.
//

import AppKit
import ImageIO
import XCTest
@testable import LocalMind

final class OlderDocumentsTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LocalMindOlder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func text(_ data: Data, named name: String) throws -> String? {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        XCTAssertTrue(DocumentImporter.supportedExtensions.contains(url.pathExtension), name)
        return DocumentImporter.extractText(from: url)
    }

    private func file(_ words: String, as type: NSAttributedString.DocumentType) throws -> Data {
        let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        return try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
    }

    func testOldWordFilesAreRead() throws {
        let words = "Lease agreement\nThe tenant pays by the 5th."
        XCTAssertEqual(try text(file(words, as: .docFormat), named: "lease.doc"), words)
        XCTAssertEqual(try text(file(words, as: .rtf), named: "really rtf.doc"), words)
        XCTAssertEqual(try text(file(words, as: .rtf), named: "lease.rtf"), words)
        let page = "<html><body><p>Saved by another program</p></body></html>"
        XCTAssertEqual(try text(Data(page.utf8), named: "page.doc"), "Saved by another program")
        XCTAssertNil(try text(Data([1, 2, 3, 4]), named: "broken.doc"))
    }

    func testPlaceholdersAndBreaksAreNotText() {
        XCTAssertEqual(OlderDocuments.plain("One\u{FFFC}\u{2028}two\u{0C}three\n"), "One\ntwo\nthree")
        XCTAssertNil(OlderDocuments.plain("\u{FFFC}\n"))
    }

    func testAPageSavedFromSafariIsRead() throws {
        let archive: [String: Any] = ["WebMainResource": [
            "WebResourceData": Data("<html><head><title>T</title></head><body><p>Caf\u{E9} opening hours</p></body></html>".utf8),
            "WebResourceMIMEType": "text/html",
            "WebResourceTextEncodingName": "UTF-8",
            "WebResourceURL": "https://example.com/"
        ] as [String: Any]]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        XCTAssertEqual(try text(data, named: "cafe.webarchive"), "Caf\u{E9} opening hours")
        XCTAssertNil(OlderDocuments.webArchiveText(Data("no".utf8)))
    }

    func testEveryPageOfATiffIsRead() throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, "public.tiff" as CFString, 2, nil))
        for word in ["INVOICE", "PAYMENT"] {
            CGImageDestinationAddImage(destination, try picture(of: word), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(OlderDocuments.pages(ofImage: data as Data).count, 2)
        XCTAssertEqual(OlderDocuments.pages(ofImage: data as Data, limit: 1).count, 1)
        let read = try XCTUnwrap(text(data as Data, named: "scan.tif")).uppercased()
        XCTAssertTrue(read.contains("INVOICE"), read)
        XCTAssertTrue(read.contains("PAYMENT"), read)
    }

    private func picture(of word: String) throws -> CGImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 900, height: 300).fill()
        word.draw(at: NSPoint(x: 100, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 80), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(bitmap.cgImage)
    }
}
