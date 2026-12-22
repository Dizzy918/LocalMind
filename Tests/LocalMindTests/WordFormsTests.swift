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

    func testQuestionWordsDontOutrankTheSubject() {
        XCTAssertEqual(LexicalIndex.searchTerms(in: "What is the warranty on the Nimbus?"), ["warranty", "nimbus"])
        XCTAssertEqual(LexicalIndex.searchTerms(in: "Колко струва това и какво има той в него?"), ["струва", "него"])
        XCTAssertEqual(LexicalIndex.searchTerms(in: "What about this?"), ["what", "about", "this"], "all there is to go by")

        // The follow-up that lost its document: several notes made of
        // the same everyday words, among many about something else.
        let boiler = UUID()
        var documents = [(id: boiler, text: "The Nimbus boiler carries a seven year warranty. Repairs go through Halvorsen Heating.")]
        for index in 0..<6 {
            documents.append((UUID(), "What about it? Note \(index): and what about the garden, the cat and the weather."))
        }
        for index in 0..<60 { documents.append((UUID(), "Quarterly figures number \(index), region north.")) }
        let query = "How long is the warranty on the Nimbus boiler, and who does the repairs when it breaks down in winter?\nWhat about it?"
        let ranking = LexicalIndex.ranking(of: LexicalIndex(documents: documents).scores(for: query))
        XCTAssertEqual(ranking, [boiler])
    }

    func testEverydayWordsAloneDontRecallAChat() {
        XCTAssertEqual(LexicalIndex.overlap(of: "Какво беше това, което трябва да купя?", with: "Какво беше това, което трябва да видя?"), 0)
        XCTAssertEqual(LexicalIndex.overlap(of: "Какво беше името на хотела в Порто?", with: "Хотелът в Порто се казва Лисабон, името му е ново."), 1)
        XCTAssertEqual(LexicalIndex.searchTerms(in: "Wann läuft der Vertrag aus und warum?"), ["lauft", "vertrag", "aus"])
    }

    func testPassagesNearTheBestAreKept() {
        let best = UUID(), close = UUID(), far = UUID()
        XCTAssertEqual(LexicalIndex.ranking(of: [far: 1, close: 5, best: 10]), [best, close])
        XCTAssertEqual(LexicalIndex.ranking(of: [:]), [])
    }
}
