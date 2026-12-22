//
//  PDFFilledInTests.swift
//  LocalMindTests
//
//  A filled-in form is read with what was filled in.
//

import AppKit
import PDFKit
import XCTest
@testable import LocalMind

final class PDFFilledInTests: XCTestCase {

    private func widget(_ type: PDFAnnotationWidgetSubtype, named name: String, at y: CGFloat) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: CGRect(x: 20, y: y, width: 200, height: 20), forType: .widget, withProperties: nil)
        annotation.widgetFieldType = type
        annotation.fieldName = name
        return annotation
    }

    func testFieldsTypedTextAndCommentsAreRead() throws {
        let page = PDFPage()
        let name = widget(.text, named: "form1[0].Page1[0].FullName[0]", at: 700)
        name.widgetStringValue = "Ann\nLee"
        page.addAnnotation(name)
        page.addAnnotation(widget(.text, named: "Phone", at: 660))

        let typed = PDFAnnotation(bounds: CGRect(x: 20, y: 600, width: 200, height: 20), forType: .freeText, withProperties: nil)
        typed.contents = "Signed in Sofia"
        page.addAnnotation(typed)
        let marked = PDFAnnotation(bounds: CGRect(x: 20, y: 560, width: 200, height: 20), forType: .highlight, withProperties: nil)
        marked.contents = "Check this"
        page.addAnnotation(marked)

        let lines = PDFFilledIn.lines(on: page)
        XCTAssertEqual(lines, ["FullName: Ann Lee", "Signed in Sofia", "Comment: Check this"])

        let document = PDFDocument()
        document.insert(page, at: 0)
        let text = try XCTUnwrap(DocumentImporter.pdfText(document, maxOCRPages: 0))
        XCTAssertTrue(text.contains("FullName: Ann Lee"))
    }

    func testFieldNamesReadPlainly() {
        XCTAssertEqual(PDFFilledIn.plainName("form1[0].Page1[0].City[0]"), "City")
        XCTAssertEqual(PDFFilledIn.plainName("Date of birth"), "Date of birth")
        XCTAssertEqual(PDFFilledIn.plainName(""), "")
    }
}
