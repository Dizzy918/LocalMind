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

    /// Which of `texts` are about `query`, among many that aren't.
    private func closeMatches(for query: String, in texts: [String]) -> [String] {
        let known = texts.map { (id: UUID(), text: $0) }
        let others = (0..<60).map { (id: UUID(), text: "Quarterly figures number \($0), region north.") }
        let matches = LexicalIndex(documents: known + others).closeMatches(for: query)
        return known.filter { matches[$0.id] != nil }.map(\.text)
    }

    func testOnlyWhatFitsTheQuestionIsACloseMatch() {
        XCTAssertEqual(closeMatches(for: "Какво беше това, което трябва да купя?",
                                    in: ["Какво беше това, което трябва да видя?"]), [])
        let hotel = "Хотелът в Порто се казва Лисабон, името му е ново."
        XCTAssertEqual(closeMatches(for: "Какво беше името на хотела в Порто?", in: [hotel]), [hotel])
        XCTAssertEqual(closeMatches(for: "проекта за къщата", in: ["проект за къща"]), ["проект за къща"])
        XCTAssertEqual(closeMatches(for: "да", in: ["да"]), [])
        XCTAssertEqual(closeMatches(for: "東京タワー", in: ["東京タワーへの行き方", "昨日の夕食"]), ["東京タワーへの行き方"])
        // One word of four, however rare, isn't what was asked about.
        XCTAssertEqual(closeMatches(for: "repair the broken window of my car", in: ["We parked the car by the river."]), [])
        XCTAssertEqual(LexicalIndex.searchTerms(in: "Wann läuft der Vertrag aus und warum?"), ["lauft", "vertrag", "aus"])
    }

    func testWordsLeadAndMeaningDecidesTheRest() {
        let named = UUID(), alike = UUID(), nearer = UUID(), unnamed = UUID()
        let words: [UUID: Double] = [named: 9, alike: 4, nearer: 4]
        let meaning: [(id: UUID, score: Double)] = [(unnamed, 0.9), (nearer, 0.7), (alike, 0.5), (named, 0.1)]
        let fused = RankFusion.combined(words: words, meaning: meaning, trust: .weak)
        XCTAssertEqual(fused.sorted { $0.value > $1.value }.map(\.key), [named, nearer, alike, unnamed])

        let onlyMeaning = RankFusion.combined(words: [:], meaning: meaning, trust: .weak)
        XCTAssertEqual(onlyMeaning.sorted { $0.value > $1.value }.map(\.key), [unnamed, nearer, alike, named])
        XCTAssertEqual(RankFusion.combined(words: words, meaning: [], trust: .weak).max { $0.value < $1.value }?.key, named)
        XCTAssertTrue(RankFusion.combined(words: [:], meaning: [], trust: .weak).isEmpty)
    }

    func testPassagesNearTheBestAreKept() {
        let best = UUID(), close = UUID(), far = UUID()
        XCTAssertEqual(LexicalIndex.ranking(of: [far: 1, close: 5, best: 10]), [best, close])
        XCTAssertEqual(LexicalIndex.ranking(of: [:]), [])
    }

    /// Adding to an index gives the one made from everything at once.
    func testAnIndexAddedToIsTheSameAsOneMadeWhole() {
        let documents = ["The boiler was figured out", "Figures for the boilers", "", "Kyoto in spring, figuring trains", "京都タワー"]
            .map { (id: UUID(), text: $0) }
        let whole = LexicalIndex(documents: documents)
        var grown = LexicalIndex(documents: Array(documents.prefix(1)))
        grown.add(Array(documents[1...2]))
        grown.add(Array(documents[3...]))
        XCTAssertEqual(grown.count, whole.count)
        for question in ["figured boiler", "kyoto trains", "京都", "nothing"] {
            let (a, b) = (whole.scores(for: question), grown.scores(for: question))
            XCTAssertEqual(Set(a.keys), Set(b.keys))
            for (id, score) in a { XCTAssertEqual(score, b[id] ?? 0, accuracy: 1e-9) }
        }
    }

    /// Enough at once to be shared out between cores.
    func testAnIndexMadeInPartsIsTheOneMadeInTurn() {
        let words = ["boiler", "boilers", "Kyoto", "invoice", "invoices", "договора", "договорът", "京都駅", "rent", "parseCalendarFeed"]
        let documents = (0..<1300).map { i in
            (id: UUID(), text: (0...(i % 7)).map { words[(i * 3 + $0 * $0) % words.count] }.joined(separator: " ") + " n\(i)")
        }
        let whole = LexicalIndex(documents: documents)
        var inTurn = LexicalIndex(documents: [])
        for start in stride(from: 0, to: documents.count, by: 100) {
            inTurn.add(Array(documents[start..<min(start + 100, documents.count)]))
        }
        XCTAssertEqual(whole.count, inTurn.count)
        XCTAssertTrue(whole.isStart(of: documents.map(\.id)))
        XCTAssertFalse(whole.isStart(of: documents.dropLast().map(\.id)))
        XCTAssertFalse(whole.isStart(of: documents.reversed().map(\.id)))
        for question in ["boiler invoice", "договор", "京都", "calendar rent", "n1299", "nothing"] {
            let (a, b) = (whole.scores(for: question), inTurn.scores(for: question))
            XCTAssertEqual(Set(a.keys), Set(b.keys), question)
            for (id, score) in a { XCTAssertEqual(score, b[id] ?? 0, accuracy: 1e-9, question) }
        }
    }
}
