import AppKit
import XCTest
@testable import LocalMind

final class WordDocumentTests: XCTestCase {

    private func save(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).docx")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private let a4 = CGSize(width: 595, height: 842)
    private let report = """
    # Report **now**

    Some *slanted* text with `code` and [a link](https://example.com/?a=1&b=2).

    3. third
    4. fourth
       - nested

    | Name | Amount |
    |:--|--:|
    | Tea & cake | 4 |

    ```python
    return "a<b"
    ```
    """

    /// macOS reads it back, as TextEdit would.
    func testAnAnswerIsAWordDocument() throws {
        let url = try save(WordDocument.answer(ChatMessage(role: .assistant, content: report), paper: a4))
        let read = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        for words in ["Report now", "Some slanted text with code and a link.", "third", "nested", "Tea & cake", "return \"a<b\""] {
            XCTAssertTrue(read.string.contains(words), "\(words) is missing from:\n\(read.string)")
        }
        XCTAssertFalse(read.string.contains("**"))
        let place = (read.string as NSString).range(of: "a link")
        let link = read.attribute(.link, at: place.location, effectiveRange: nil)
        XCTAssertEqual((link as? URL)?.absoluteString ?? link as? String, "https://example.com/?a=1&b=2")
    }

    /// And the app's own reader of Word files.
    func testAChatIsAWordDocument() throws {
        var answer = ChatMessage(role: .assistant, content: report)
        answer.sources = [MessageSource(documentName: "Lease.pdf", snippet: "…")]
        let picture = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let question = ChatMessage(role: .user, content: "Write it \u{1}up", imageData: ModelImage.jpegData(from: picture))
        let data = WordDocument.chat(title: "Trip <plan>", messages: [question, answer], paper: a4)
        let text = try XCTUnwrap(DocumentImporter.extractText(from: save(data)))
        for words in ["Trip <plan>", "You", "Write it up", "LocalMind", "Report now", "Sources: Lease.pdf"] {
            XCTAssertTrue(text.contains(words), "\(words) is missing from:\n\(text)")
        }
        XCTAssertNotNil(data.range(of: Data("word/media/picture1.jpeg".utf8)))
    }

    func testListsCountOnFromWhereTheyWere() {
        XCTAssertEqual(WordDocument.number(of: "3."), 3)
        XCTAssertEqual(WordDocument.number(of: "12)"), 12)
        XCTAssertNil(WordDocument.number(of: "•"))
        XCTAssertNil(WordDocument.number(of: "a."))
    }

    func testChecksums() {
        XCTAssertEqual(ZipWriter.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testASavedAnswerIsNamedAfterItsHeading() {
        XCTAssertEqual(ConversationExport.title(ofAnswer: "Sure!\n\n## A **letter**\n\nDear"), "A letter")
        XCTAssertEqual(ConversationExport.title(ofAnswer: "One two three four five six seven eight nine"), "One two three four five six seven eight")
        XCTAssertEqual(ConversationExport.title(ofAnswer: ""), "Answer")
    }

    /// The page an answer's PDF is made from has no title of the app's own.
    @MainActor
    func testAnAnswersPageHoldsOnlyTheAnswer() {
        let page = SaveAnswerMenu.page(for: ChatMessage(role: .assistant, content: "Dear Ann,"), title: "Dear Ann")
        XCTAssertTrue(page.contains("<p>Dear Ann,</p>"))
        XCTAssertFalse(page.contains("<h1>"))
        XCTAssertFalse(page.contains("LocalMind"))
    }
}
