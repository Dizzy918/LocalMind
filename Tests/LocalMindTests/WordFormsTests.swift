//
//  WordFormsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class WordFormsTests: XCTestCase {

    func testFormsOfOneWordAreRecognised() {
        for (a, b) in [("договорът", "договора"), ("къща", "къщата"), ("книги", "книга"), ("rechnung", "rechnungen"), ("проекта", "проект")] {
            XCTAssertTrue(LexicalIndex.areForms(a, b), "\(a) \(b)")
            XCTAssertTrue(LexicalIndex.areForms(b, a), "\(b) \(a)")
        }
        for (a, b) in [("инструкция", "институт"), ("град", "градинарство"), ("за", "зад"), ("e4021", "e4022"), ("пътува", "пътник")] {
            XCTAssertFalse(LexicalIndex.areForms(a, b), "\(a) \(b)")
        }
    }

    func testOtherFormsCountForLessAndOnlyWhenAsked() {
        let exact = UUID(), form = UUID(), other = UUID()
        let index = LexicalIndex(documents: [
            (form, "Срокът на договора е две години."),
            (exact, "Когато изтече договорът, пишете ни."),
            (other, "Котката яде в седем часа.")
        ])
        XCTAssertEqual(Set(index.scores(for: "договорът").keys), [exact])
        let scores = index.scores(for: "договорът", anyForm: true)
        XCTAssertEqual(Set(scores.keys), [exact, form])
        XCTAssertGreaterThan(scores[exact] ?? 0, scores[form] ?? 0)
    }
}
