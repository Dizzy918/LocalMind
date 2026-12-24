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

    func testTablesKeepTheirRows() throws {
        let cells = [["Item", "Cost"], ["Rent", "900"], ["Power", "60.50"], ["Water", "20"]]
        let table = NSTextTable()
        table.numberOfColumns = 2
        let text = NSMutableAttributedString(string: "Our costs\n")
        for (row, values) in cells.enumerated() {
            for (column, value) in values.enumerated() {
                let style = NSMutableParagraphStyle()
                style.textBlocks = [NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)]
                text.append(NSAttributedString(string: value + "\n", attributes: [.paragraphStyle: style]))
            }
        }
        text.append(NSAttributedString(string: "Split in two.\n"))
        XCTAssertEqual(OlderDocuments.keepingRows(of: text), "Our costs\nItem | Cost\nRent | 900\nPower | 60.50\nWater | 20\nSplit in two.\n")
        for (type, name) in [(NSAttributedString.DocumentType.rtf, "costs.rtf"), (.docFormat, "costs.doc")] {
            let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
            let read = try XCTUnwrap(self.text(data, named: name))
            XCTAssertTrue(read.contains("Item | Cost\nRent | 900\nPower | 60.50\nWater | 20"), "\(name): \(read)")
            XCTAssertTrue(read.contains("Cost: total 980.5"), "\(name): \(read)")
            XCTAssertTrue(read.hasSuffix("Split in two."), "\(name): \(read)")
        }
    }

    func testRichTextWithPicturesIsRead() throws {
        // A folder, as TextEdit saves it.
        let package = folder.appendingPathComponent("Trip.rtfd")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try file("Day one\nThe harbour", as: .rtf).write(to: package.appendingPathComponent("TXT.rtf"))
        try Data([1]).write(to: package.appendingPathComponent("harbour.png"))
        XCTAssertEqual(DocumentImporter.extractText(from: package), "Day one\nThe harbour")
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [folder]).map(\.lastPathComponent), ["Trip.rtfd"])
    }

    /// Columns far apart, drawn row by row as most banks' programs do, or a
    /// column at a time.
    func testABankStatementInAPDFIsAddedUp() throws {
        let rows = [
            ["01/03/2026", "Opening balance", "", "1,000.00"], ["02/03/2026", "CARD LIDL 412", "20.50", "979.50"],
            ["05/03/2026", "SALARY ACME", "2,100.00", "3,079.50"], ["14/03/2026", "CARD CINEMA CITY", "12.00", "3,067.50"],
            ["20/03/2026", "CARD LIDL 88", "15.25", "3,052.25"]
        ]
        for isByColumn in [false, true] {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            let consumer = try XCTUnwrap(CGDataConsumer(data: data))
            let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
            pdf.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
            func draw(_ row: Int, _ column: Int) {
                let place = NSPoint(x: [50, 130, 380, 480][column], y: 700 - row * 22)
                (rows[row][column] as NSString).draw(at: place, withAttributes: [.font: NSFont.systemFont(ofSize: 10)])
            }
            for first in 0..<(isByColumn ? 4 : rows.count) {
                for second in 0..<(isByColumn ? rows.count : 4) { isByColumn ? draw(second, first) : draw(first, second) }
            }
            NSGraphicsContext.restoreGraphicsState()
            pdf.endPDFPage()
            pdf.closePDF()
            let read = try XCTUnwrap(text(data as Data, named: "statement \(isByColumn).pdf"))
            XCTAssertEqual(
                TableQuestions.results(for: "How much did I spend at Lidl?", in: [read]),
                ["In the statement, 2 rows mention “Lidl”: Money out total 35.75, average 17.88"], read
            )
        }
    }

    func testAPageSavedFromChromeIsRead() throws {
        let saved = """
        From: <Saved by Blink>
        Snapshot-Content-Location: https://example.com/hours
        Subject: Opening hours
        MIME-Version: 1.0
        Content-Type: multipart/related; type="text/html"; boundary="----MultipartBoundary--x----"

        ------MultipartBoundary--x----
        Content-Type: text/html
        Content-Transfer-Encoding: quoted-printable

        <html><head><title>Opening hours</title></head><body><p>Caf=C3=A9 from ni=
        ne</p></body></html>
        ------MultipartBoundary--x----
        Content-Type: text/css
        Content-Transfer-Encoding: quoted-printable

        p { color: red }
        ------MultipartBoundary--x------
        """
        XCTAssertEqual(try text(Data(saved.utf8), named: "hours.mhtml"), "Café from nine")
    }

    func testAFictionBookIsRead() throws {
        let book = """
        <?xml version="1.0" encoding="windows-1251"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><description><title-info><genre>prose</genre>
        <author><first-name>Иван</first-name><last-name>Вазов</last-name></author><book-title>Под игото</book-title><lang>bg</lang></title-info>
        <document-info><author><nickname>someone</nickname></author><id>123</id></document-info></description>
        <body><section><title><p>Гост</p></title><p>Тази прохладна <emphasis>майска</emphasis> вечер</p><empty-line/><p>Край</p></section></body>
        <binary id="cover.jpg" content-type="image/jpeg">AAAA</binary></FictionBook>
        """
        let text = try XCTUnwrap(text(XCTUnwrap(book.data(using: .windowsCP1251)), named: "book.fb2"))
        XCTAssertEqual(
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            ["Иван Вазов", "Под игото", "Гост", "Тази прохладна майска вечер", "Край"]
        )
    }

    func testLinksSavedToTheDesktopStandForTheirPages() throws {
        func address(_ data: Data, _ name: String) throws -> String? {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return WebPageImporter.address(inLinkFile: url)?.absoluteString
        }
        let link = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.com/a?b=1"], format: .binary, options: 0)
        XCTAssertEqual(try address(link, "A.webloc"), "https://example.com/a?b=1")
        XCTAssertEqual(try address(Data("[InternetShortcut]\r\nURL=https://example.com/\r\n".utf8), "B.url"), "https://example.com/")
        XCTAssertNil(try address(Data("[InternetShortcut]\r\nURL=file:///etc/passwd\r\n".utf8), "C.url"))
        XCTAssertNil(try address(link, "D.txt"))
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
