import AppKit
import XCTest
@testable import LocalMind

final class ProofreadingTests: XCTestCase {
    private func changes(_ old: String, _ new: String, isRewrite: Bool = false) -> [String] {
        Proofreading.edits(from: old, to: new, isRewrite: isRewrite).map { "\($0.old)>\($0.new)" }
    }

    func testCorrectionsAreApart() {
        XCTAssertEqual(changes("I has two apple.", "I have two apples."), ["has>have", "apple>apples"])
        XCTAssertEqual(changes("teh quikc fox", "the quick fox"), ["teh>the", "quikc>quick"])
        XCTAssertEqual(changes("Nothing wrong.", "Nothing wrong."), [])
        XCTAssertEqual(changes("He dont know", "He doesn't know"), ["dont>doesn't"])
    }

    func testAWordThatMovesIsOneChange() {
        XCTAssertEqual(changes("Today me and Anna has left", "Today Anna and I have left").count, 1)
        XCTAssertEqual(changes("I has a cat and it have fleas", "I have a cat and it has fleas"), ["has>have", "have>has"], "far apart")
    }

    @MainActor func testMisspellingsInOtherLanguagesAreToldFromGrammar() throws {
        let text = "Вчера отидохме в библеотеката и взехме две книги за децата."
        // On some Macs it's on the list and knows no mistakes.
        let nonsense = NSSpellChecker.shared.checkSpelling(of: "жшщъфц", startingAt: 0, language: "bg", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        try XCTSkipUnless(NSSpellChecker.shared.availableLanguages.contains("bg") && nonsense.location != NSNotFound, "no Bulgarian dictionary on this Mac")
        let language = try XCTUnwrap(ProofreadDesk.spellingLanguage(of: text))
        XCTAssertEqual(language, "bg")
        func kind(_ old: String, _ new: String) -> Proofreading.Kind {
            ProofreadDesk.kind(of: .init(range: NSRange(location: 0, length: 0), old: old, new: new), in: language)
        }
        XCTAssertEqual(kind("библеотеката", "библиотеката"), .spelling)
        XCTAssertEqual(kind("книга", "книги"), .grammar)
        XCTAssertNil(ProofreadDesk.spellingLanguage(of: "We went to the library and took two books."))
    }

    func testWhatsPutInOrTakenOutTakesAWordAlong() {
        XCTAssertEqual(changes("Well I think so", "Well, I think so"), ["Well>Well,"])
        XCTAssertEqual(changes("I saw cat", "I saw a cat"), ["cat>a cat"])
        XCTAssertEqual(changes("good , and", "good, and"), ["good ,>good,"])
        XCTAssertEqual(changes("apples  and pears", "apples and pears"), ["apples  and>apples and"])
        XCTAssertEqual(changes("cat sat", "The cat sat"), ["cat>The cat"])
        XCTAssertEqual(changes("The end", "The end."), ["end>end."])
        for (old, new) in [("the the dog", "the dog"), ("a very very big dog", "a very big dog")] {
            let edits = Proofreading.edits(from: old, to: new)
            XCTAssertEqual(edits.count, 1)
            XCTAssertEqual(edits.first.map { Proofreading.applying($0, to: old) }, new)
        }
    }

    func testQuotesAndLineBreaksAreLeftAlone() {
        XCTAssertEqual(changes("It's \"fine\" - really", "It’s “fine” – really"), [])
        XCTAssertEqual(changes("One.\n\nTwo.", "One. Two."), [])
        XCTAssertEqual(changes("One tow.\nThree", "One two.\nThree"), ["tow>two"])
    }

    func testARewrittenSentenceIsOneChange() {
        let old = "We are of the opinion that it is good. Bye now."
        let new = "We think that it is good. Bye now."
        XCTAssertEqual(changes(old, new, isRewrite: true), ["are of the opinion>think"])
        let edits = Proofreading.edits(from: "Please do find the file. Thanks a lot.", to: "Here you find a file. Many thanks.", isRewrite: true)
        XCTAssertEqual(edits.count, 2, "not across the end of a sentence")
    }

    func testAllTakenGiveTheNewText() {
        let pairs = [
            ("We was very happy too hear that the the new windows arrived in good condition , and", "We were very happy to hear that the new windows arrived in good condition, and"),
            ("If its urgent please write to me direct.", "If it's urgent, please write to me directly."),
            ("😀 teh 👩‍👩‍👧 famly", "😀 the 👩‍👩‍👧 family"), ("今天天气很好吗", "今天的天气很好吗"),
            ("", "Something"), ("Gone", ""), ("a", "b c d"), ("( a", "(a"), ("x,y", "x, y")
        ]
        for (old, new) in pairs {
            for isRewrite in [false, true] {
                var text = "…" + old, edits = Proofreading.edits(from: old, to: new, at: 1, isRewrite: isRewrite)
                while let edit = edits.last {
                    XCTAssertEqual((text as NSString).substring(with: edit.range), edit.old)
                    text = Proofreading.applying(edit, to: text)
                    edits = Proofreading.remaining(edits, after: edit)
                }
                XCTAssertEqual(text, "…" + new)
                // And in the order they're read.
                (text, edits) = ("…" + old, Proofreading.edits(from: old, to: new, at: 1, isRewrite: isRewrite))
                while let edit = edits.first {
                    text = Proofreading.applying(edit, to: text)
                    edits = Proofreading.remaining(edits, after: edit)
                }
                XCTAssertEqual(text, "…" + new)
            }
        }
    }

    func testWritingOnMovesThem() {
        let old = "I has two apple."
        let edits = Proofreading.edits(from: old, to: "I have two apples.")
        let written = "Hello! I has two apple."
        let moved = Proofreading.moved(edits, from: old, to: written)
        XCTAssertEqual(moved.map { (written as NSString).substring(with: $0.range) }, ["has", "apple"])
        XCTAssertEqual(Proofreading.moved(edits, from: old, to: "I had two apple.").map(\.old), ["apple"])
        XCTAssertEqual(Proofreading.moved(edits, from: old, to: ""), [])
    }

    func testKinds() {
        func kind(_ old: String, _ new: String) -> Proofreading.Kind {
            Proofreading.kind(of: Proofreading.Edit(range: NSRange(location: 0, length: 0), old: old, new: new)) { $0 != "definately" }
        }
        XCTAssertEqual(kind("definately", "definitely"), .spelling)
        XCTAssertEqual(kind("has", "have"), .grammar)
        XCTAssertEqual(kind("monday", "Monday"), .capitals)
        XCTAssertEqual(kind("well", "well,"), .punctuation)
        XCTAssertEqual(kind("its", "it's"), .punctuation)
        XCTAssertEqual(kind("good ,", "good,"), .spacing)
        XCTAssertEqual(kind("very ", ""), .needless)
        XCTAssertEqual(kind("are of the opinion", "think"), .wording)
    }

    func testAnAnswerIsNoCorrection() {
        let letter = "Can you tell me when the next train to Lisbon leaves from here?"
        XCTAssertFalse(Proofreading.isCorrection("I'm sorry, but I have no access to live timetables. Please ask at the station.", of: letter))
        XCTAssertTrue(Proofreading.isCorrection("Can you tell me when the next train to Lisbon leaves?", of: letter))
        XCTAssertTrue(Proofreading.isCorrection("I have two.", of: "I has tow."))
    }
}
