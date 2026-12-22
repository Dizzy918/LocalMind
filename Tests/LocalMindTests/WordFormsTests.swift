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

    func testOtherFormsCountForLess() {
        let exact = UUID(), form = UUID(), other = UUID()
        let index = LexicalIndex(documents: [
            (form, "Срокът на договора е две години."),
            (exact, "Когато изтече договорът, пишете ни."),
            (other, "Котката яде в седем часа.")
        ])
        let scores = index.scores(for: "договорът")
        XCTAssertEqual(Set(scores.keys), [exact, form])
        XCTAssertGreaterThan(scores[exact] ?? 0, scores[form] ?? 0)
    }

    func testEnglishPluralsFindTheSingular() {
        let invoice = UUID(), code = UUID()
        let index = LexicalIndex(documents: [
            (invoice, "Send the invoice to the accounting office."),
            (code, "Error E4021 means the filter is full.")
        ])
        XCTAssertEqual(Set(index.scores(for: "Where do invoices go?").keys), [invoice])
        XCTAssertEqual(index.scores(for: "What is E4022?"), [:], "codes have no other forms")
    }

    /// A form found once doesn't make an everyday word a rare one.
    func testAWordAndItsFormsAreWeighedAsOne() {
        let subject = UUID()
        var documents = [(id: UUID(), text: "The figures figured in it."), (id: subject, text: "The figures for the boiler.")]
        for index in 0..<20 { documents.append((UUID(), "The figures for quarter \(index).")) }
        let ranking = LexicalIndex.ranking(of: LexicalIndex(documents: documents).scores(for: "figured boiler"))
        XCTAssertEqual(ranking.first, subject)
    }

    func testNamesFromCodeAreFoundByTheirWords() {
        XCTAssertEqual(LexicalIndex.tokenize("parseCalendarFeed()"), ["parsecalendarfeed", "parse", "calendar", "feed"])
        XCTAssertEqual(LexicalIndex.tokenize("HTTPServer userID"), ["httpserver", "http", "server", "userid", "user", "id"])
        for whole in ["iPhone", "eBay", "NASA", "Ivan", "E4021", "PDFs", "mRNAs", "HeLa"] {
            XCTAssertEqual(LexicalIndex.tokenize(whole), [whole.lowercased()])
        }
        let feed = UUID()
        let index = LexicalIndex(documents: [(feed, "func parseCalendarFeed(_ data: Data) {}"), (UUID(), "func openWindow() {}")])
        XCTAssertEqual(LexicalIndex.ranking(of: index.scores(for: "Where is the calendar feed read?")), [feed])
    }

    func testArabicArticleIsLookedPast() {
        XCTAssertEqual(LexicalIndex.tokenize("العقد والعقد بالعقد للعقد عقد"), ["عقد", "عقد", "عقد", "عقد", "عقد"])
        XCTAssertEqual(LexicalIndex.tokenize("الله"), ["الله"], "too short to be a word without it")
        let contract = UUID()
        let index = LexicalIndex(documents: [(contract, "ينتهي العقد في شهر مايو."), (UUID(), "القطة تأكل في السابعة.")])
        XCTAssertEqual(Set(index.scores(for: "متى ينتهي عقد الإيجار؟").keys), [contract])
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
