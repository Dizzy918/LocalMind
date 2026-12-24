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
        let now = Date(timeIntervalSince1970: 1_000_000)
        var card = StudyCard(front: "Q", back: "A")
        var waits: [Double] = []
        for _ in 1...4 {
            card.answer(.good, now: now)
            waits.append(card.due.timeIntervalSince(now) / 86_400)
        }
        XCTAssertEqual(waits, [1, 3, 7, 16])
        XCTAssertEqual(card.wait(after: .good), "in 5 weeks")
        XCTAssertEqual(card.wait(after: .again), "soon")
        card.answer(.again, now: now)
        XCTAssertEqual(card.step, 0)
        XCTAssertLessThan(card.due.timeIntervalSince(now), 120)
        card.answer(.easy, now: now)
        XCTAssertEqual(card.step, 2)
        for _ in 1...20 { card.answer(.easy, now: now) }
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
}
