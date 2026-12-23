//
//  DocumentTalkTests.swift
//  LocalMindTests
//
//  When a question gets passages of the user's documents, and when they stay
//  out of it.
//

import XCTest
@testable import LocalMind

final class DocumentTalkTests: XCTestCase {
    func testAMessageAboutDocumentsIsSearchedWhateverItsWords() {
        for text in [
            "Summarize my notes", "What's in the PDF?", "Обобщи файловете", "Fasse die Dokumente zusammen",
            "Résume les fichiers", "总结这些文件", "この書類は何ですか",
        ] {
            XCTAssertNil(DocumentTalk.subject(of: text), text)
        }
        XCTAssertEqual(DocumentTalk.subject(of: "Write a poem about the autumn rain"), "Write a poem about the autumn rain")
        XCTAssertEqual(DocumentTalk.subject(of: "Напиши стихотворение за есента"), "Напиши стихотворение за есента")
    }

    func testWithAFileAttachedThatIsTheDocumentMeant() {
        let guide = ComposerAttachment(name: "Kyoto.txt", fullText: "The temples open at six.")
        let summary = ComposerAttachment.message(text: "Summarize this document", attachments: [guide])
        XCTAssertTrue(DocumentTalk.subject(of: summary)?.contains("temples open at six") == true)
        let question = ComposerAttachment.message(text: "Does this fit the rental agreement?", attachments: [guide])
        XCTAssertEqual(DocumentTalk.subject(of: question), "Does this fit the rental agreement?")
    }

    func testTheIndexKnowsWhatItHasNothingOn() {
        let index = LexicalIndex(documents: [
            "The tenant pays the rent on the first day of each month.",
            "Dogs are welcome in the house and are kept on a lead in the hallway.",
            "The landlord repairs the boiler within a week.",
            "The deposit is two months of rent and is returned within thirty days.",
            "Bicycles are stored in the cellar.",
        ].map { (UUID(), $0) })
        XCTAssertEqual(index.isAbout("Are dogs allowed in the hallway of the house?"), true)
        XCTAssertEqual(index.isAbout("When does the landlord repair a broken boiler?"), true)
        XCTAssertEqual(index.isAbout("Write a short poem about autumn rain falling on city roofs"), false)
        XCTAssertEqual(index.isAbout("Explain quantum entanglement simply, with pictures"), false)
        XCTAssertNil(index.isAbout("How much is it?"), "too short to tell")
        XCTAssertNil(index.isAbout("And the deposit?"))
    }
}
