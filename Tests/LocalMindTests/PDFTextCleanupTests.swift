//
//  PDFTextCleanupTests.swift
//  LocalMindTests
//
//  Words a PDF breaks or draws with joined letters, made findable again.
//

import XCTest
@testable import LocalMind

final class PDFTextCleanupTests: XCTestCase {

    func testJoinedLettersAreSpelledOut() {
        XCTAssertEqual(PDFTextCleanup.clean("The con\u{FB01}guration of the o\u{FB03}ce \u{FB02}oor"),
                       "The configuration of the office floor")
        XCTAssertTrue(LexicalIndex.tokenize(PDFTextCleanup.clean("con\u{FB01}guration")).contains("configuration"))
    }

    func testAWordSplitOverTwoLinesIsPutBackTogether() {
        XCTAssertEqual(PDFTextCleanup.clean("Read the infor-\nmation below."), "Read the information below.")
        XCTAssertEqual(PDFTextCleanup.clean("Der Vertrag über Verpflich-\n  tungen"), "Der Vertrag über Verpflichtungen")
        XCTAssertEqual(PDFTextCleanup.clean("infor-\nmation and docu-\nments"), "information and documents")
    }

    func testAHyphenThatBelongsToTheWordStays() {
        XCTAssertEqual(PDFTextCleanup.clean("A well-\nknown fact. It is well-known."), "A well-known fact. It is well-known.")
        XCTAssertEqual(PDFTextCleanup.clean("A long-\nterm plan: the term is long."), "A long-term plan: the term is long.")
        XCTAssertEqual(PDFTextCleanup.clean("state-of-the-\nart"), "state-of-the-\nart")
        XCTAssertEqual(PDFTextCleanup.clean("Ein-\nund Ausgabe"), "Ein-\nund Ausgabe")
    }

    func testListsNumbersAndNamesAreLeftAlone() {
        for text in ["Items -\nfirst", "2020-\n2021", "Smith-\nJones", "One line.\nAnother line.", ""] {
            XCTAssertEqual(PDFTextCleanup.clean(text), text)
        }
    }

    func testSoftHyphensAreRemoved() {
        XCTAssertEqual(PDFTextCleanup.clean("infor\u{AD}\nmation and docu\u{AD}ments"), "information and documents")
    }
}
