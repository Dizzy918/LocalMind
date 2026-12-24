import XCTest
@testable import LocalMind

final class TranslatingTests: XCTestCase {
    func testATextInTheChosenLanguageGoesTheOtherWay() {
        func target(_ chosen: String, _ detected: String?, _ recent: [String] = []) -> String {
            Translating.target(chosen: chosen, detected: detected, recent: recent, home: "bg")
        }
        XCTAssertEqual(target("bg", "de"), "bg")
        XCTAssertEqual(target("bg", nil), "bg")
        XCTAssertEqual(target("bg", "bg", ["bg", "fr"]), "fr")
        XCTAssertEqual(target("bg", "bg"), "en")
        XCTAssertEqual(target("en", "en"), "bg")
        XCTAssertEqual(target("pt-BR", "pt", ["de"]), "de")
    }

    func testTheLanguageOfTheMac() {
        XCTAssertEqual(Translating.home(preferred: ["bg-BG", "en-US"]), "bg")
        XCTAssertEqual(Translating.home(preferred: ["zh-Hant-TW"]), "zh-Hant")
        XCTAssertEqual(Translating.home(preferred: ["pt-PT"]), "pt-PT")
        XCTAssertEqual(Translating.home(preferred: ["tlh", "no-NO"]), "nb")
        XCTAssertEqual(Translating.home(preferred: []), "en")
    }

    func testOnlyTheTranslationIsRead() {
        XCTAssertEqual(Translating.read("<think>hm</think>\n<text>\nHallo\n</text>"), "Hallo")
        XCTAssertEqual(Translating.read("Hallo\n</te"), "Hallo")
        XCTAssertEqual(Translating.read("a < b"), "a < b")
        XCTAssertEqual(Translating.read("5 <"), "5")
    }

    func testTheSpacesAroundAPartStay() {
        let around = Translating.surroundings(of: "\n one two\n\n")
        XCTAssertEqual(around.before, "\n ")
        XCTAssertEqual(around.after, "\n\n")
        XCTAssertEqual(Translating.surroundings(of: "\n\n").before, "\n\n")
        XCTAssertEqual(Translating.surroundings(of: "\n\n").after, "")
    }

    func testThePromptNamesTheLanguageAndWhatCameBefore() {
        let prompt = Translating.prompt(part: "Hi\n\n", into: "bg", after: "Здравей")
        XCTAssertTrue(prompt.contains("Translate into Bulgarian:\n\n<text>\nHi\n</text>"))
        XCTAssertTrue(prompt.contains("Здравей"))
        XCTAssertEqual(Translating.context(from: "one two three", characters: 8), "three")
    }

    func testRemarksAroundTheTranslationGo() {
        XCTAssertEqual(Translating.read("Here is the translation into German:\n\nHallo", of: "Hello"), "Hallo")
        XCTAssertEqual(Translating.read("**Превод:**\nЗдравей", of: "Hello"), "Здравей")
        XCTAssertEqual(Translating.read("```\nHallo\n```", of: "Hello"), "Hallo")
        XCTAssertEqual(Translating.read("<translation>Hallo</translation>", of: "Hello"), "Hallo")
        // Not what the text itself has.
        XCTAssertEqual(Translating.read("Die Übersetzung:\nHallo", of: "The translation:\nHello"), "Die Übersetzung:\nHallo")
        XCTAssertEqual(Translating.read("```\nx = 1\n```", of: "```\nx = 1\n```"), "```\nx = 1\n```")
        XCTAssertEqual(Translating.read("Er sagte:\nHallo", of: "He said\nHello"), "Er sagte:\nHallo")
    }
}
