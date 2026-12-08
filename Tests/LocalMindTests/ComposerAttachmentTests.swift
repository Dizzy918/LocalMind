//
//  ComposerAttachmentTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class ComposerAttachmentTests: XCTestCase {

    func testTheTypedTextComesFirstAndEachFileFolds() {
        let message = ComposerAttachment.message(text: "  Compare these \n", attachments: [
            ComposerAttachment(name: "a.txt", fullText: "first"),
            ComposerAttachment(name: "b.md", fullText: "```sh\nmake\n```")
        ])
        XCTAssertEqual(message, "Compare these\n\n📄 a.txt:\n```\nfirst\n```\n\n📄 b.md:\n````\n```sh\nmake\n```\n````")
        XCTAssertEqual(MessageMarkdownView.parse(message), [
            .text("Compare these"),
            .attachment(name: "a.txt", text: "first"),
            .attachment(name: "b.md", text: "```sh\nmake\n```")
        ])
    }

    func testAFileAloneIsAMessage() {
        let message = ComposerAttachment.message(text: " \n", attachments: [ComposerAttachment(name: "q.csv", fullText: "x,1")])
        XCTAssertEqual(message, "📄 q.csv:\n```\nx,1\n```")
        XCTAssertEqual(ComposerAttachment.message(text: "Hi", attachments: []), "Hi")
    }

    func testALongFileIsCutWithANote() {
        let attachment = ComposerAttachment(name: "book.txt", fullText: String(repeating: "a", count: ComposerAttachment.characterLimit + 25))
        XCTAssertTrue(attachment.text.hasPrefix(String(repeating: "a", count: ComposerAttachment.characterLimit)))
        XCTAssertTrue(attachment.text.hasSuffix("\n[… 25 more characters not included]"))
        XCTAssertEqual(ComposerAttachment(name: "s.txt", fullText: "short").text, "short")
    }

    func testPastedTextGoesBackAsPastedAndAFileAsSent() {
        let pasted = ComposerAttachment(name: ComposerAttachment.pastedTextName, fullText: "log line 1\nlog line 2")
        XCTAssertTrue(pasted.isPastedText)
        XCTAssertEqual(pasted.editableText, "log line 1\nlog line 2")
        XCTAssertEqual(MessageMarkdownView.parse(pasted.messageText), [.attachment(name: "Pasted text", text: "log line 1\nlog line 2")])
        let file = ComposerAttachment(name: "a.txt", fullText: "hi")
        XCTAssertFalse(file.isPastedText)
        XCTAssertEqual(file.editableText, "📄 a.txt:\n```\nhi\n```")
        XCTAssertLessThan(ComposerAttachment.pasteThreshold, ComposerAttachment.characterLimit)
    }

    func testFindingAWordInAFileOpensIt() {
        XCTAssertTrue(AttachmentBlockView.contains("Revenue rose in Q3", "revenue"))
        XCTAssertTrue(AttachmentBlockView.contains("Café menu", "cafe"))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", "profit"))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", ""))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", nil))
    }

    func testWaitingFilesSurviveAsADraft() throws {
        let files = [ComposerAttachment(name: "a.txt", fullText: "one"), ComposerAttachment(name: "b.txt", fullText: "two")]
        let decoded = try JSONDecoder().decode([ComposerAttachment].self, from: JSONEncoder().encode(files))
        XCTAssertEqual(decoded, files)
        let id = UUID()
        XCTAssertNotEqual(DataStore.draftAttachmentsKey(for: id), DataStore.draftKey(for: id))
    }
}
