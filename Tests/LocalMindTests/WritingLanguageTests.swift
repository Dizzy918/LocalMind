import XCTest
@testable import LocalMind

final class WritingLanguageTests: XCTestCase {
    func testATopicsLanguageIsNamed() {
        func name(_ text: String, _ preferred: String...) -> String? { WritingLanguage.name(of: text, preferred: preferred) }
        XCTAssertEqual(name("the French Revolution", "en-US"), "English")
        XCTAssertEqual(name("bees", "en-GB"), "English")
        XCTAssertEqual(name("Spanish verbs for the kitchen", "bg-BG", "en-US"), "English")
        XCTAssertEqual(name("Пчели", "bg-BG", "en-US"), "Bulgarian")
        XCTAssertEqual(name("Втората световна война", "bg-BG"), "Bulgarian")
        XCTAssertEqual(name("Die Geschichte der Französischen Revolution und ihre Folgen", "en-US"), "German")
        XCTAssertNil(name("Пчели", "en-US"), "it could be several")
        XCTAssertNil(name("42", "en-US"))
    }

    func testAPromptNamesIt() {
        XCTAssertTrue(StudyCards.prompt(topic: "x", text: nil, count: 5, language: "English").contains("- Write in English, unless the topic asks for another language"))
        XCTAssertTrue(SlideWriting.prompt(topic: "x", text: "y", count: 5, language: "Bulgarian").contains("- Write in Bulgarian\n"))
        XCTAssertTrue(PodcastWriting.prompt(topic: "x", text: nil, lines: 5).contains("- Write in the language of the subject\n"))
    }
}
