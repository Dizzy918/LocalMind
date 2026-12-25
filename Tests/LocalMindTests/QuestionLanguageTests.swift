import XCTest
@testable import LocalMind

final class QuestionLanguageTests: XCTestCase {
    private let english = "The town lost most of the water it pumped before it reached a tap, and the pipes broke often."
    private let bulgarian = "Градът губеше по-голямата част от водата, преди тя да стигне до чешмите, а тръбите се чупеха често."

    func testAQuestionInAnotherLanguageIsPutInTheDocuments() {
        XCTAssertEqual(QuestionLanguage.toSearchIn(for: "Колко струва проектът?", texts: [english])?.language, "English")
        XCTAssertEqual(QuestionLanguage.toSearchIn(for: "How much did the project cost?", texts: [bulgarian])?.language, "Bulgarian")
        XCTAssertEqual(QuestionLanguage.toSearchIn(for: "Wie viel Wasser ging in der Stadt verloren und warum?", texts: [english])?.language, "English")
    }

    func testOneInTheSameLanguageIsLeftAsItIs() {
        XCTAssertNil(QuestionLanguage.toSearchIn(for: "How much did the project cost?", texts: [english]))
        XCTAssertNil(QuestionLanguage.toSearchIn(for: "Колко струва проектът?", texts: [bulgarian, bulgarian]))
        XCTAssertNil(QuestionLanguage.toSearchIn(for: "Да?", texts: [english]), "too short to tell")
        XCTAssertNil(QuestionLanguage.toSearchIn(for: "Колко струва проектът?", texts: []))
    }

    func testDocumentsInBothAreLookedThroughInBoth() {
        let found = QuestionLanguage.toSearchIn(for: "Колко струва проектът?", texts: [english, bulgarian])
        XCTAssertEqual(found?.language, "English")
        XCTAssertEqual(found?.isBesides, true)
        XCTAssertEqual(QuestionLanguage.toSearchIn(for: "Колко струва проектът?", texts: [english])?.isBesides, false)
    }

    func testTheReplyIsReadWithoutQuotes() {
        XCTAssertEqual(QuestionLanguage.read("<think>hm</think>\n\"How much was it?\"\n"), "How much was it?")
        XCTAssertNil(QuestionLanguage.read("  "))
    }
}
