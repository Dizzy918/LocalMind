import XCTest
@testable import LocalMind

final class StudyCardListTests: XCTestCase {
    private func pairs(_ text: String) -> [[String]] { StudyCards.list(text).map { [$0.front, $0.back] } }

    func testAListFromAnkiIsRead() {
        let deck = StudyDeck(title: "Bees", cards: [StudyCard(front: "Say \"hi\"", back: "a\tb"), StudyCard(front: "One", back: "1\n2")])
        XCTAssertEqual(pairs(deck.ankiText), [["Say \"hi\"", "a\tb"], ["One", "1\n2"]], "what's saved for it comes back")
        let anki = "#separator:tab\n#html:true\n#guid column:1\n#notetype column:2\n#deck column:3\n#tags column:6\n"
            + "x1\tBasic\tSpanish\t<b>la abeja</b> [sound:a.mp3]\tthe bee<br>an insect\tanimals\nx2\tBasic\tSpanish\tel r&amp;b\tR&amp;B\t\n"
        XCTAssertEqual(pairs(anki), [["la abeja", "the bee\nan insect"], ["el r&b", "R&B"]])
    }

    func testOtherListsAreRead() {
        let bees = [["la abeja", "the bee"], ["la miel", "the honey"]]
        XCTAssertEqual(pairs("la abeja\tthe bee\r\nla miel\tthe honey\r\n"), bees)
        XCTAssertEqual(pairs("la abeja - the bee\nla miel - the honey"), bees)
        XCTAssertEqual(pairs("la abeja = the bee\n\nla miel = the honey"), bees)
        XCTAssertEqual(pairs("la abeja: the bee\nla miel: the honey"), bees)
        XCTAssertEqual(pairs("Front,Back\nla abeja,the bee\nla miel,\"the honey\""), bees)
        XCTAssertEqual(pairs("la abeja;the bee\nla miel;the honey"), bees)
        XCTAssertEqual(pairs("Q: la abeja\nA: the bee\n\nQ: la miel\nA: the honey"), bees)
        XCTAssertEqual(pairs("| Term | Meaning |\n|---|---|\n| la abeja | the bee |\n| la miel | the honey |"), bees)
        XCTAssertEqual(pairs("one,\"two, three\"\nfour,five"), [["one", "two, three"], ["four", "five"]])
    }

    func testWhatIsntAListIsLeftAlone() {
        XCTAssertEqual(pairs(""), [])
        XCTAssertEqual(pairs("\n \n"), [])
        XCTAssertEqual(pairs("Bees are kept for their honey.\nThey live in hives."), [])
        XCTAssertEqual(pairs("\t\n\t"), [])
        XCTAssertEqual(pairs("\"never closed\tx"), [])
    }

    func testCardsAreAskedTheOtherWayRound() {
        let card = StudyCard(front: "la abeja", back: "the bee")
        var deck = StudyDeck(title: "Spanish", cards: [card])
        XCTAssertEqual(deck.sides(of: card).asked, "la abeja")
        deck.isReversed = true
        XCTAssertEqual(deck.sides(of: card).asked, "the bee")
        XCTAssertEqual(deck.sides(of: card).answer, "la abeja")
    }

    func testATypedAnswerIsRightButForCapitalsAndMarks() {
        XCTAssertTrue(StudyDeck.isRight("The  bee", for: "the bee."))
        XCTAssertTrue(StudyDeck.isRight("bee", for: "Bee (an insect)"))
        XCTAssertTrue(StudyDeck.isRight("canción", for: "cancio\u{301}n"))
        XCTAssertFalse(StudyDeck.isRight("cancion", for: "canción"))
        XCTAssertFalse(StudyDeck.isRight("", for: "..."))
        XCTAssertFalse(StudyDeck.isRight("a bee", for: "the bee"))
        XCTAssertTrue(StudyDeck.isRight("+", for: "+"))
    }
}
