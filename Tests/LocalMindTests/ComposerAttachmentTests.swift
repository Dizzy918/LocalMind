//
//  ComposerAttachmentTests.swift
//  LocalMindTests
//

import AppKit
import XCTest
@testable import LocalMind

final class ComposerAttachmentTests: XCTestCase {

    func testEachFileFoldsAndTheQuestionComesLast() {
        let message = ComposerAttachment.message(text: "  Compare these \n", attachments: [
            ComposerAttachment(name: "a.txt", fullText: "first"),
            ComposerAttachment(name: "b.md", fullText: "```sh\nmake\n```")
        ])
        XCTAssertEqual(message, "📄 a.txt:\n```\nfirst\n```\n\n📄 b.md:\n````\n```sh\nmake\n```\n````\n\nCompare these")
        XCTAssertEqual(MessageMarkdownView.parse(message), [
            .attachment(name: "a.txt", text: "first"),
            .attachment(name: "b.md", text: "```sh\nmake\n```"),
            .text("Compare these")
        ])
    }

    func testSummarizeFromTheServicesMenuFoldsTheSelection() {
        let request = ServicesProvider.summaryRequest(for: "The quarterly report\nshows revenue up.")
        XCTAssertEqual(request.prompt, "📄 Selected text:\n```\nThe quarterly report\nshows revenue up.\n```\n\nSummarize this.")
        XCTAssertEqual(request.title, "Summary: The quarterly report shows revenue up.")
        let parts = ComposerAttachment.split(request.prompt)
        XCTAssertEqual(parts.text, "Summarize this.")
        XCTAssertEqual(parts.attachments.map(\.name), ["Selected text"])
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

    func testASentMessageComesApartAgain() {
        let files = [ComposerAttachment(name: "a.txt", fullText: "first"), ComposerAttachment(name: "b.md", fullText: "```sh\nmake\n```\n\n")]
        let sent = ComposerAttachment.message(text: "Compare\n\nthese", attachments: files)
        let parts = ComposerAttachment.split(sent)
        XCTAssertEqual(parts.text, "Compare\n\nthese")
        XCTAssertEqual(parts.attachments.map(\.name), ["a.txt", "b.md"])
        XCTAssertEqual(parts.attachments.map(\.text), ["first", "```sh\nmake\n```\n\n"])
        XCTAssertEqual(ComposerAttachment.message(text: parts.text, attachments: parts.attachments), sent)

        // Sent before files went first: the text, then the files.
        let older = ComposerAttachment.split("Compare\n\nthese\n\n" + files.map(\.messageText).joined(separator: "\n\n"))
        XCTAssertEqual(older.text, "Compare\n\nthese")
        XCTAssertEqual(older.attachments.map(\.text), ["first", "```sh\nmake\n```\n\n"])

        let alone = ComposerAttachment.split(ComposerAttachment.message(text: "", attachments: [files[0]]))
        XCTAssertEqual(alone.text, "")
        XCTAssertEqual(alone.attachments.map(\.text), ["first"])

        // A file cut to size comes back as it was sent, not cut again.
        let long = ComposerAttachment(name: "book.txt", fullText: String(repeating: "a", count: ComposerAttachment.characterLimit + 5))
        XCTAssertEqual(ComposerAttachment.split(ComposerAttachment.message(text: "", attachments: [long])).attachments.first?.text, long.text)

        // Something written after a quoted file keeps it all as text.
        for typed in ["See\n\n📄 notes.txt:\n```\nhi\n```\nand tell me", "📄 notes.txt:\n```\nhi\n```\nand tell me", "📄 cut.txt:\n```\nno end"] {
            XCTAssertEqual(ComposerAttachment.split(typed).text, typed)
            XCTAssertTrue(ComposerAttachment.split(typed).attachments.isEmpty)
        }
        XCTAssertEqual(ComposerAttachment.split("Just a question").text, "Just a question")
    }

    func testDocumentsAreSearchedWithTheQuestionAndTheFilesStart() {
        let book = ComposerAttachment(name: "novel.txt", fullText: "Chapter one. " + String(repeating: "word ", count: 20_000))
        let query = ChatGenerationService.retrievalQuery(from: ComposerAttachment.message(text: "Who is the narrator?", attachments: [book]))
        XCTAssertTrue(query.hasPrefix("Who is the narrator?\n\nnovel.txt\nChapter one."))
        XCTAssertEqual(query.count, 2_000)
        XCTAssertFalse(query.contains("```"))
        XCTAssertEqual(ChatGenerationService.retrievalQuery(from: "  What's in my notes?  "), "What's in my notes?")
        XCTAssertEqual(ChatGenerationService.retrievalQuery(from: ""), "")
    }

    func testAFollowUpIsSearchedWithWhatCameBeforeIt() {
        let long = "What does my home insurance policy say about water damage from a burst pipe in the kitchen?"
        func chat(_ questions: String..., answer: String = "Answer.") -> [ChatMessage] {
            questions.flatMap { [ChatMessage(role: .user, content: $0), ChatMessage(role: .assistant, content: answer)] }
        }
        func query(_ messages: [ChatMessage]) -> String? { ChatGenerationService.followUpQuery(in: messages) }
        XCTAssertEqual(query(chat("Unrelated", long, "And mould?")), long + "\nAnswer.\nAnd mould?")
        XCTAssertEqual(query(chat(long, "And mould?", "Why?")), long + "\nAnd mould?\nAnswer.\nWhy?")
        XCTAssertNil(query(chat("And mould?")))
        XCTAssertNil(query(chat("Hello", String(repeating: long, count: 2))), "it says enough itself")
        XCTAssertNil(query([]))

        let answer = "<think>Hm.</think>" + String(repeating: "Covered up to 5,000. ", count: 40)
        let cut = query(chat(long, answer: answer) + [ChatMessage(role: .user, content: "And mould?")])
        XCTAssertEqual(cut, long + "\n" + String(repeating: "Covered up to 5,000. ", count: 40).prefix(400) + "\nAnd mould?")
        let failed = query(chat(long, answer: "⚠️ Can't reach Ollama.") + [ChatMessage(role: .user, content: "And mould?")])
        XCTAssertEqual(failed, long + "\nAnd mould?", "an error says nothing about the subject")
    }

    func testFilesLongerThanTheContextSayHowToFitThem() {
        let ollama = ComposerAttachment.contextWarning(attachmentTokens: 25_400, contextLength: 4096, backend: .ollama)
        XCTAssertEqual(ollama, "These files come to about 25K tokens, more than the 4K the model reads at once, so only part of them will reach it. Raise the context window in Settings → Chat → Generation Parameters, or add them to the knowledge base, which sends only the passages a question needs.")
        XCTAssertNil(ComposerAttachment.contextWarning(attachmentTokens: 3_000, contextLength: 4096, backend: .ollama))
        XCTAssertNil(ComposerAttachment.contextWarning(attachmentTokens: 25_400, contextLength: 32_768, backend: .ollama))
        let atLimit = ComposerAttachment.contextWarning(attachmentTokens: 25_400, contextLength: 8192, backend: .ollama, isModelsLimit: true)
        XCTAssertTrue(atLimit?.contains("Use a model that reads more") == true)
        XCTAssertFalse(atLimit?.contains("Raise the context window") == true)
        // Apple's model has a size of its own whatever the setting says.
        let apple = ComposerAttachment.contextWarning(attachmentTokens: AppleIntelligence.contextWindow + 900, contextLength: 32_768_000, backend: .appleFoundationModels)
        XCTAssertEqual(apple?.contains("use a model on Ollama"), true)
        // Another server's window is the one it loaded the model with.
        XCTAssertNil(ComposerAttachment.contextWarning(attachmentTokens: 90_000, contextLength: 4096, backend: .openAICompatible))
        let loaded = ComposerAttachment.contextWarning(attachmentTokens: 90_000, contextLength: 4096, backend: .openAICompatible, serverWindow: 32_768)
        XCTAssertEqual(loaded?.contains("Load the model with a longer context"), true)
        XCTAssertNil(ComposerAttachment.contextWarning(attachmentTokens: 9_000, contextLength: 4096, backend: .openAICompatible, serverWindow: 32_768))
        XCTAssertEqual(ComposerAttachment.roundedThousands(640), "640")
        XCTAssertEqual(ComposerAttachment.roundedThousands(8192), "8K")

        let file = ComposerAttachment(name: "a.txt", fullText: "one two three")
        XCTAssertEqual(file.tokenEstimate, TokenEstimator.estimate("one two three"))
        XCTAssertEqual(file.sizeLabel, "13 characters")
        XCTAssertEqual(ComposerAttachment(name: "b.txt", fullText: "a\nb").sizeLabel, "2 lines")
    }

    func testAFolderIsOneAttachmentWithEachFileUnderItsPath() {
        let folder = ComposerAttachment.folder(
            named: "app",
            files: [("Sources/main.swift", "print(1)"), ("README.md", "# App\n```sh\nmake\n```")],
            skipped: 3,
            source: URL(fileURLWithPath: "/tmp/app", isDirectory: true)
        )
        XCTAssertEqual(folder.name, "app (2 files)")
        XCTAssertEqual(folder.text, "── Sources/main.swift ──\nprint(1)\n\n── README.md ──\n# App\n```sh\nmake\n```\n\n[… 3 more files not included]")
        XCTAssertEqual(MessageMarkdownView.parse(folder.messageText), [.attachment(name: "app (2 files)", text: folder.text)])
        XCTAssertEqual(ComposerAttachment.folder(named: "notes", files: [("a.txt", "x")]).name, "notes (1 file)")
        let app = URL(fileURLWithPath: "/Users/me/app", isDirectory: true)
        XCTAssertEqual(ComposerAttachment.relativePath(of: URL(fileURLWithPath: "/Users/me/app/Sources/main.swift"), in: app), "Sources/main.swift")
        XCTAssertEqual(ComposerAttachment.relativePath(of: URL(fileURLWithPath: "/Users/me/application/x.swift"), in: app), "x.swift")
        XCTAssertFalse(ComposerAttachment.folder(named: "notes", files: [("a.txt", "x")], skipped: 1).text.contains("files not"))
    }

    func testTheSameFileDroppedAgainReplacesItself() {
        let url = URL(fileURLWithPath: "/tmp/notes.txt")
        let first = ComposerAttachment(name: "notes.txt", fullText: "old", source: url)
        let other = ComposerAttachment(name: "plan.txt", fullText: "plan", source: URL(fileURLWithPath: "/tmp/plan.txt"))
        let again = ComposerAttachment(name: "notes.txt", fullText: "new", source: url)
        let waiting = ComposerAttachment.adding(again, to: [first, other])
        XCTAssertEqual(waiting.map(\.text), ["new", "plan"])

        // Pasted text has no source: each paste is its own.
        let paste = ComposerAttachment(name: ComposerAttachment.pastedTextName, fullText: "log")
        XCTAssertEqual(ComposerAttachment.adding(paste, to: [paste]).count, 2)
    }

    func testFindingAWordInAFileOpensIt() {
        XCTAssertTrue(AttachmentBlockView.contains("Revenue rose in Q3", "revenue"))
        XCTAssertTrue(AttachmentBlockView.contains("Café menu", "cafe"))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", "profit"))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", ""))
        XCTAssertFalse(AttachmentBlockView.contains("Revenue", nil))
    }

    func testWaitingFilesSurviveAsADraft() throws {
        let files = [
            ComposerAttachment(name: "a.txt", fullText: "one", source: URL(fileURLWithPath: "/tmp/a.txt")),
            ComposerAttachment(name: "Post — example.com", fullText: "two", source: URL(string: "https://example.com/post")),
            ComposerAttachment(name: ComposerAttachment.pastedTextName, fullText: "three")
        ]
        let decoded = try JSONDecoder().decode([ComposerAttachment].self, from: JSONEncoder().encode(files))
        XCTAssertEqual(decoded, files)
        XCTAssertEqual(decoded.map(\.tokenEstimate), files.map(\.tokenEstimate))
        XCTAssertEqual(decoded.map(\.source?.absoluteString), ["file:///tmp/a.txt", "https://example.com/post", nil])

        // Saved before files remembered where they came from.
        let older = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"a.txt","text":"one"}]"#
        let restored = try JSONDecoder().decode([ComposerAttachment].self, from: Data(older.utf8))
        XCTAssertEqual(restored.first?.text, "one")
        XCTAssertNil(restored.first?.source)
        let id = UUID()
        XCTAssertNotEqual(DataStore.draftAttachmentsKey(for: id), DataStore.draftKey(for: id))
    }

    func testFindGoesToTheBlockWithTheWords() {
        let blocks = MessageMarkdownView.parse("""
        Intro

        ## Costs

        - rent
        - Café bills

        | Item | Price |
        |---|---|
        | Train | 40 |

        ```swift
        let total = 40
        ```
        """)
        func first(_ term: String?) -> Int? { MessageMarkdownView.places(in: blocks, holding: term).first }
        XCTAssertEqual(first("costs"), 1)
        XCTAssertEqual(first("cafe"), 2)
        XCTAssertEqual(first("40"), 3, "the first of two")
        XCTAssertEqual(first("total"), 4)
        XCTAssertNil(first("nowhere"))
        XCTAssertNil(first(" "))
        XCTAssertNil(first(nil))
    }

    /// Find went from message to message, past everything but the first
    /// place in a long answer.
    func testFindStopsAtEveryPlaceInALongAnswer() {
        let question = ChatMessage(role: .user, content: "Which trains go to Kyoto?")
        let answer = ChatMessage(role: .assistant, content: "The fast trains.\n\n## Trains\n\nNothing here.\n\n- a train\n- another train")
        let places = ConversationExport.places(of: " TRAIN ", in: [question, answer])
        XCTAssertEqual(places.map(\.messageID), [question.id, answer.id, answer.id, answer.id])
        XCTAssertEqual(places.map(\.place), [0, 0, 1, 2])
        XCTAssertEqual(ConversationExport.places(of: "train.\n\n## T", in: [answer]).count, 0)
        XCTAssertEqual(ConversationExport.places(of: "trains.\n\n## T", in: [answer]).count, 1, "over two blocks")
        XCTAssertTrue(ConversationExport.places(of: " ", in: [answer]).isEmpty)
    }

    /// Beside a file the Finder puts its name, as text; the file is what's
    /// meant.
    @MainActor
    func testSummarizingFilesFromTheFinderTakesTheFiles() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("LocalMindTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let provider = ServicesProvider()
        var files: [URL] = [], texts: [String] = []
        provider.onSummarizeFiles = { files = $0 }
        provider.onSummarize = { texts.append($0) }
        var problem: NSString = ""

        let file = URL(fileURLWithPath: "/tmp/report.pdf")
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        item.setString("report.pdf", forType: .string)
        board.clearContents()
        board.writeObjects([item])
        provider.summarizeWithLocalMind(board, userData: "", error: &problem)
        XCTAssertEqual(files.map(\.path), ["/tmp/report.pdf"])
        XCTAssertEqual(texts, [])

        board.clearContents()
        board.setString("Some words", forType: .string)
        provider.summarizeWithLocalMind(board, userData: "", error: &problem)
        XCTAssertEqual(texts, ["Some words"])
    }
}
