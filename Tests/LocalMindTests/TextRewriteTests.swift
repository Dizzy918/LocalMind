import AppKit
import XCTest
@testable import LocalMind

final class TextRewriteTests: XCTestCase {
    func testTheReplacementIsTheTextAloneWithTheSelectionsEnds() {
        func new(_ reply: String, _ original: String = "teh cat sat") -> String? {
            TextRewrite.replacement(from: reply, for: original)
        }
        XCTAssertEqual(new("The cat sat."), "The cat sat.")
        XCTAssertEqual(new("The cat sat.\n", "  teh cat sat\n\n"), "  The cat sat.\n\n")
        XCTAssertEqual(new("<think>\nteh → the\n</think>\n\nThe cat sat."), "The cat sat.")
        XCTAssertEqual(new("Here is the corrected text:\n\nThe cat sat."), "The cat sat.")
        XCTAssertEqual(new("**Corrected text:**\nThe cat sat."), "The cat sat.")
        XCTAssertEqual(new("<text>\nThe cat sat.\n</text>"), "The cat sat.")
        XCTAssertEqual(new("```text\nThe cat sat.\n```"), "The cat sat.")
        XCTAssertEqual(new("\"The cat sat.\""), "The cat sat.")
        XCTAssertEqual(new("“The cat sat.”"), "The cat sat.")
        XCTAssertNil(new("<think>Hm.</think>"))
    }

    /// What the text had of its own isn't taken for something the model put
    /// around it.
    func testWhatWasInTheTextStays() {
        func same(_ text: String) {
            XCTAssertEqual(TextRewrite.replacement(from: text, for: text), text)
        }
        same("Here is the list:\n- milk\n- eggs")
        same("\"To be or not to be\"")
        same("```\nlet a = 1\n```")
        same("Use <text> in the SVG.")
        XCTAssertEqual(
            TextRewrite.replacement(from: "\"Yes\" and \"no\"", for: "'Yes' and 'no'"), "\"Yes\" and \"no\"")
    }

    func testATextTooLongForTheModelIsRefused() {
        XCTAssertTrue(TextRewrite.fits(tokens: 1000, window: 4096))
        XCTAssertFalse(TextRewrite.fits(tokens: 2000, window: 4096))
    }

    /// The other app waits for the pasteboard: the answer is on it when the
    /// method returns. After a failure nothing is: a selection left there was
    /// put back without its formatting.
    @MainActor
    func testTheServiceAnswersOnThePasteboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("LocalMindTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let provider = ServicesProvider()
        provider.onRewrite = { text, rewrite in
            try await Task.sleep(for: .milliseconds(100))
            guard rewrite == .correct else { throw TextRewriteError.cutShort }
            return text.replacingOccurrences(of: "teh", with: "the")
        }
        var problem: NSString = ""

        board.clearContents()
        board.setString(" teh cat\n", forType: .string)
        provider.correctWithLocalMind(board, userData: "", error: &problem)
        XCTAssertEqual(board.string(forType: .string), " the cat\n")
        XCTAssertEqual(problem, "")

        provider.rewriteWithLocalMind(board, userData: "", error: &problem)
        XCTAssertNil(board.string(forType: .string))
        XCTAssertEqual(problem as String, TextRewriteError.cutShort.localizedDescription)
    }

    private func formatted(_ parts: [(String, [NSAttributedString.Key: Any])]) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        for (words, look) in parts { text.append(NSAttributedString(string: words, attributes: look)) }
        return text
    }

    /// The text in pieces of one look each: "teh *broken* cat".
    private func marked(_ text: NSAttributedString) -> String {
        var result = ""
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { look, range, _ in
            let words = text.attributedSubstring(from: range).string
            result += look[.link] != nil ? "[\(words)]" : look[.underlineStyle] != nil ? "*\(words)*" : words
        }
        return result
    }

    func testACorrectionKeepsTheFormatting() throws {
        let line: [NSAttributedString.Key: Any] = [.underlineStyle: 1]
        let link: [NSAttributedString.Key: Any] = [.link: try XCTUnwrap(URL(string: "https://example.com"))]
        let text = formatted([("Teh ", [:]), ("brokn", line), (" cat sat on ", [:]), ("teh mat", link)])
        XCTAssertFalse(FormattedRewrite.isPlain(text))
        XCTAssertTrue(FormattedRewrite.isPlain(formatted([("Teh cat", line)])))

        func new(_ words: String) -> String { marked(FormattedRewrite.applying(words, to: text)) }
        XCTAssertEqual(new("The broken cat sat on the mat"), "The *broken* cat sat on [the mat]")
        XCTAssertEqual(new("The broken cat sat on the mat."), "The *broken* cat sat on [the mat].")
        XCTAssertEqual(new("The broken cat, it seems, sat on the mat"), "The *broken* cat, it seems, sat on [the mat]")
        XCTAssertEqual(FormattedRewrite.applying("Something else entirely", to: text).string, "Something else entirely")
        XCTAssertEqual(FormattedRewrite.applying("", to: text).string, "")
    }

    func testPicturesStayInTheText() {
        let text = formatted([("Look: ", [:])])
        text.append(NSAttributedString(attachment: NSTextAttachment()))
        text.append(NSAttributedString(string: " teh cat"))
        XCTAssertFalse(FormattedRewrite.isPlain(text))
        XCTAssertEqual(FormattedRewrite.words(of: text), "Look:  teh cat")
        XCTAssertEqual(FormattedRewrite.applying("Look: the cat", to: text).string.filter { $0 == "\u{FFFC}" }.count, 1)
    }

    /// Whatever the change, what comes out is the new text.
    func testTheWordsAreAlwaysTheNewOnes() {
        let words = ["a", "b", " ", ".", "é", "👍🏽", "\n"]
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            func some() -> String { (0..<Int.random(in: 0...8, using: &random)).map { _ in words.randomElement()! }.joined() }
            let old = some(), new = some()
            XCTAssertEqual(FormattedRewrite.applying(new, to: NSAttributedString(string: old)).string, new, "\(old) → \(new)")
        }
    }

    /// macOS keeps a service without NSRequiredContext out of the menu until
    /// it's ticked in System Settings: none of LocalMind's were ever seen.
    @MainActor
    func testEveryServiceShowsInTheMenuAndHasItsMethod() throws {
        let services = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
        XCTAssertEqual(services.count, 5)
        for service in services {
            let message = try XCTUnwrap(service["NSMessage"] as? String)
            XCTAssertNotNil(service["NSRequiredContext"] as? [String: Any], message)
            XCTAssertTrue(ServicesProvider().responds(to: NSSelectorFromString("\(message):userData:error:")), message)
        }
    }
}
