import XCTest
@testable import LocalMind

final class StudyDeckTests: XCTestCase {
    private func pairs(_ reply: String) -> [String] { StudyCards.read(reply).map { "\($0.front) → \($0.back)" } }

    func testCardsAreReadHoweverTheyAreWritten() {
        let expected = ["What do bees make? → Honey", "Who leads a hive? → The queen"]
        XCTAssertEqual(pairs("Q: What do bees make?\nA: Honey\n\nQ: Who leads a hive?\nA: The queen"), expected)
        XCTAssertEqual(pairs("Here are your cards:\n\n1. **Q:** What do bees make?\n   **A:** Honey\n2. **Q:** Who leads a hive?\n   **A:** The queen\n\nGood luck!"), expected)
        XCTAssertEqual(pairs("**Question 1:** What do bees make?\n**Answer:** Honey\n---\n**Question 2:** Who leads a hive?\n**Answer:** The queen"), expected)
        XCTAssertEqual(pairs("**Q: What do bees make?**\nA: Honey\n**Q: Who leads a hive?**\nA: The queen"), expected)
        XCTAssertEqual(pairs("<think>Q: No?\nA: No</think>Front: What do bees make?\nBack: Honey\nFront: Who leads a hive?\nBack: The queen"), expected)
    }

    func testLongAnswersAndHalfCards() {
        XCTAssertEqual(pairs("Q: Two uses of wax?\nA:\n- Candles\n- Polish\n\nQ: Cut off"), ["Two uses of wax? → - Candles\n- Polish"])
        XCTAssertEqual(pairs("Hello from the test model."), [])
        XCTAssertEqual(pairs("Q: Same?\nA: 1\nQ: same?\nA: 2"), ["Same? → 1"])
        XCTAssertEqual(pairs("Въпрос: Какво правят пчелите?\nОтговор: Мед"), ["Какво правят пчелите? → Мед"])
        XCTAssertEqual(pairs("Q: What is **wax**?\nA: It's **soft**"), ["What is **wax**? → It's **soft**"])
    }

    func testAKnownCardWaitsLongerEachTime() {
        var now = Date(timeIntervalSince1970: 1_000_000)
        var card = StudyCard(front: "Q", back: "A")
        var waits: [Double] = []
        for _ in 1...4 {
            card.answer(.good, now: now)
            waits.append(card.due.timeIntervalSince(now) / 86_400)
            now = card.due
        }
        XCTAssertEqual(waits, [1, 3, 7, 16])
        XCTAssertEqual(card.wait(after: .good, now: now), "in 5 weeks")
        XCTAssertEqual(card.wait(after: .again, now: now), "soon")
        card.answer(.again, now: now)
        XCTAssertEqual(card.step, 0)
        XCTAssertLessThan(card.due.timeIntervalSince(now), 120)
        card.answer(.easy, now: now)
        XCTAssertEqual(card.step, 2)
        for _ in 1...20 { card.answer(.easy, now: card.due) }
        XCTAssertEqual(card.step, StudyCard.days.count - 1)
    }

    func testOnlyDueCardsAreAsked() {
        let now = Date()
        var later = StudyCard(front: "Later", back: "1")
        later.answer(.good, now: now)
        let deck = StudyDeck(title: "Bees", cards: [later, StudyCard(front: "New", back: "2")])
        XCTAssertEqual(deck.due(at: now).map(\.front), ["New"])
        XCTAssertEqual(deck.due(at: now.addingTimeInterval(90_000)).count, 2)
    }

    func testAQuizHasTheRightAnswerOnceAmongOthers() {
        var generator = SystemRandomNumberGenerator()
        let cards = (1...8).map { StudyCard(front: "Q\($0)", back: "Answer \($0)") }
        let quiz = QuizQuestion.quiz(of: cards, using: &generator)
        XCTAssertEqual(Set(quiz.map(\.card.id)), Set(cards.map(\.id)))
        for question in quiz {
            XCTAssertEqual(question.choices.count, 4)
            XCTAssertEqual(Set(question.choices).count, 4)
            XCTAssertTrue(question.choices.contains(question.card.back))
        }
        XCTAssertEqual(QuizQuestion.quiz(of: Array(cards.prefix(1)), using: &generator), [])
        XCTAssertEqual(QuizQuestion.quiz(of: Array(cards.prefix(3)), using: &generator).first?.choices.count, 3)
    }

    func testALongTextIsReadAllThrough() {
        let text = (1...2000).map { "Sentence number \($0)." }.joined(separator: " ")
        let sample = StudyCards.sample(of: text, limit: 3000)
        XCTAssertLessThan(sample.count, 3200)
        XCTAssertTrue(sample.contains("number 1."))
        XCTAssertTrue(sample.contains("number 1000") || sample.contains("number 12"))
        XCTAssertTrue(sample.hasSuffix("number 2000."))
        XCTAssertEqual(StudyCards.sample(of: "Short", limit: 3000), "Short")
    }

    func testCardsInOtherShapes() {
        let expected = ["What is a hive? → A bee's home", "Who leads it? → The queen"]
        for reply in [
            "1. Q: What is a hive? A: A bee's home\n2. Q: Who leads it? A: The queen",
            "| # | Question | Answer |\n|---|---|---|\n| 1 | What is a hive? | A bee's home |\n| 2 | Who leads it? | The queen |",
            "**Card 1**\nQ: What is a hive?\nA: A bee's home\nCard 2:\nQ: Who leads it?\nA: The queen",
            "```json\n{\"cards\": [{\"question\": \"What is a hive?\", \"answer\": \"A bee's home\"}, {\"front\": \"Who leads it?\", \"back\": \"The queen\"}]}\n```",
            "1. What is a hive?\n   - A bee's home\n2. Who leads it?\n   - The queen",
            "1. **What is a hive?** – A bee's home\n2. **Who leads it?** – The queen",
            "*Q: What is a hive?*\n*A: A bee's home*\n\n*Q: Who leads it?*\n*A: The queen*"
        ] { XCTAssertEqual(pairs(reply), expected, reply) }
        XCTAssertEqual(pairs("问：什么？\n答：蜂蜜"), ["什么？ → 蜂蜜"])
        // Initials aren't labels, and a list of steps isn't cards.
        XCTAssertEqual(pairs("Q: Who wrote it?\nA: Two people:\nA. A. Milne\nF. Scott"), ["Who wrote it? → Two people:\nA. A. Milne\nF. Scott"])
        XCTAssertEqual(pairs("1. Open the file\n   - Check it\n2. Close it\n   - Done"), [])
    }

    func testACardLookedAtEarlyIsntPutOff() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var card = StudyCard(front: "Q", back: "A")
        card.answer(.good, now: now)
        let due = card.due
        for _ in 1...5 { card.answer(.easy, now: now.addingTimeInterval(600)) }
        XCTAssertEqual(card.step, 1)
        XCTAssertEqual(card.due, due)
        XCTAssertEqual(card.wait(after: .easy, now: now), "tomorrow")
        // Not known is not known, whenever it's asked.
        card.answer(.again, now: now.addingTimeInterval(600))
        XCTAssertEqual(card.step, 0)
        // And known a moment later, it goes on.
        card.answer(.good, now: now.addingTimeInterval(610))
        XCTAssertEqual(card.step, 1)
    }

    func testBlankCardsAreNeverDue() {
        XCTAssertEqual(StudyDeck(title: "Bees", cards: [StudyCard(front: "Wax?", back: " "), StudyCard(front: "", back: "")]).due().count, 0)
    }

    func testMoreCardsAreOtherOnes() {
        XCTAssertTrue(StudyCards.prompt(topic: "Bees", text: nil, count: 5, known: ["What is wax?"]).contains("  - What is wax?"))
        XCTAssertFalse(StudyCards.prompt(topic: "Bees", text: nil, count: 5).contains("Other facts"))
    }

    func testCardsADeckHasAreNotAddedAgain() {
        let deck = StudyDeck(title: "Bees", cards: [StudyCard(front: "What is wax?", back: "Comb")])
        let found = [StudyCard(front: "what is **wax**", back: "Else"), StudyCard(front: "Who lays eggs?", back: "The queen")]
        XCTAssertEqual(deck.new(found).map(\.front), ["Who lays eggs?"])
    }

    func testDecksAreWrittenForAnki() {
        let deck = StudyDeck(title: "Bees", cards: [
            StudyCard(front: "Wax?", back: "Comb"), StudyCard(front: "", back: "nothing"),
            StudyCard(front: "Say \"bee\"", back: "One\nTwo"),
        ])
        XCTAssertEqual(deck.ankiText, "#separator:tab\n#html:false\nWax?\tComb\n\"Say \"\"bee\"\"\"\t\"One\nTwo\"\n")
    }

    func testDecksMadeBeforeStillOpen() throws {
        let deck = StudyDeck(title: "Bees", cards: [StudyCard(front: "Wax?", back: "Comb")], source: "About bees")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(deck)) as? [String: Any])
        XCTAssertNotNil(old.removeValue(forKey: "source"))
        let read = try JSONDecoder().decode(StudyDeck.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(read.source)
        XCTAssertEqual(read.cards, deck.cards)
    }

    func testAnswersThatDifferByAFullStopAreOne() {
        var generator = SystemRandomNumberGenerator()
        let cards = [("Who leads?", "The queen"), ("Who lays eggs?", "The queen."), ("What's made?", "Honey"), ("Of what?", "Nectar")]
            .map { StudyCard(front: $0.0, back: $0.1) }
        for question in QuizQuestion.quiz(of: cards, using: &generator) { XCTAssertEqual(question.choices.count, 3, "\(question.choices)") }
    }

    func testABlankCardIsntTheNextDue() {
        var known = StudyCard(front: "Wax?", back: "Comb")
        known.answer(.good)
        XCTAssertEqual(StudyDeck(title: "Bees", cards: [StudyCard(front: "", back: ""), known]).nextDue, known.due)
    }
}
