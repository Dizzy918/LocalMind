//
//  ToolResultFittingTests.swift
//  LocalMindTests
//
//  What a model is given of a tool's result when all of it doesn't fit.
//

import XCTest
@testable import LocalMind

final class ToolResultFittingTests: XCTestCase {

    private let page = String(repeating: "The museum opens at nine and closes at five. ", count: 2000)

    func testAnswersQuotedTogetherShareTheWindow() {
        let long = String(repeating: "The river runs to the sea. ", count: 900)
        let shared = ToolResultFitting.sharing(["Short.", long, long], promptTokens: 200, window: 4096)
        XCTAssertEqual(shared[0], "Short.")
        XCTAssertTrue(shared[1].hasPrefix("The river runs"))
        XCTAssertTrue(shared[1].hasSuffix("[Cut short to fit the context window.]"))
        XCTAssertLessThan(shared.reduce(0) { $0 + TokenEstimator.estimate($1) }, 4096 - 1024)

        // Left alone when there's room, or when the window isn't known.
        XCTAssertEqual(ToolResultFitting.sharing(["a", "b"], promptTokens: 10, window: 4096), ["a", "b"])
        XCTAssertEqual(ToolResultFitting.sharing([long], promptTokens: 10, window: nil), [long])
        XCTAssertEqual(ToolResultFitting.sharing([], promptTokens: 10, window: 4096), [])
    }

    func testAFileIsCutToLeaveTheQuestionItsRoom() {
        let file = ComposerAttachment(name: "Museum.txt", fullText: page)
        let message = ComposerAttachment.message(text: "When does it open?", attachments: [file])
        let fitted = ToolResultFitting.fittingFiles(in: message, promptTokens: 300, window: 4096)
        XCTAssertTrue(fitted.hasSuffix("When does it open?"))
        XCTAssertTrue(fitted.contains("Museum.txt"))
        XCTAssertTrue(fitted.contains("Cut short"))
        XCTAssertLessThan(TokenEstimator.estimate(fitted) + 300, 4096 - 900)

        XCTAssertEqual(ToolResultFitting.fittingFiles(in: message, promptTokens: 300, window: nil), message)
        XCTAssertEqual(ToolResultFitting.fittingFiles(in: page, promptTokens: 300, window: 4096), page, "words are never cut")
        let short = ComposerAttachment.message(text: "Why?", attachments: [ComposerAttachment(name: "a.txt", fullText: "Because.")])
        XCTAssertEqual(ToolResultFitting.fittingFiles(in: short, promptTokens: 300, window: 4096), short)
    }

    func testAMessageIsCutToASize() {
        let message = ComposerAttachment.message(text: "What's first?", attachments: [
            ComposerAttachment(name: "report.txt", fullText: (1...3000).map { "Line \($0) of the report." }.joined(separator: "\n")),
            ComposerAttachment(name: "recipe.txt", fullText: "Butter, flour, sugar.")
        ])
        for size in [1500, 6000] {
            let cut = ToolResultFitting.fittingFiles(in: message, toTokens: size)
            XCTAssertLessThanOrEqual(TokenEstimator.estimate(cut), size + 20)
            XCTAssertGreaterThan(TokenEstimator.estimate(cut), size * 2 / 3)
            let parts = ComposerAttachment.split(cut)
            XCTAssertEqual(parts.text, "What's first?")
            XCTAssertTrue(parts.attachments[0].text.hasPrefix("Line 1 of the report."))
            XCTAssertEqual(parts.attachments[1].text, "Butter, flour, sugar.")
        }
    }

    private func tokens(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) { $0 + TokenEstimator.estimate($1.content) }
    }

    func testALongResultLeavesRoomForTheQuestion() {
        let messages = [
            ChatMessage(role: .user, content: "When does the museum open?"),
            ChatMessage(role: .assistant, content: ""),
            ChatMessage(role: .tool, content: page)
        ]
        let fitted = ToolResultFitting.fitted(messages, promptTokens: 200, window: 4096)
        XCTAssertEqual(fitted[0].content, messages[0].content)
        XCTAssertTrue(fitted[2].content.hasPrefix("The museum opens at nine"))
        XCTAssertTrue(fitted[2].content.contains("Cut short"), "the model is told there's more")
        XCTAssertLessThan(tokens(fitted) + 200, 4096 - 900)
        XCTAssertGreaterThan(tokens(fitted), 2000, "and gets as much as there's room for")
    }

    func testShortResultsAreLeftWhole() {
        let messages = [
            ChatMessage(role: .user, content: "Compare them"),
            ChatMessage(role: .tool, content: "It is 14 degrees."),
            ChatMessage(role: .tool, content: page)
        ]
        let fitted = ToolResultFitting.fitted(messages, promptTokens: 100, window: 8192)
        XCTAssertEqual(fitted[1].content, "It is 14 degrees.")
        XCTAssertTrue(fitted[2].content.contains("Cut short"))

        let small = Array(messages.prefix(2))
        XCTAssertEqual(ToolResultFitting.fitted(small, promptTokens: 100, window: 4096).map(\.content), small.map(\.content))
    }

    func testAFullHistoryStillLeavesRoomForTheResult() {
        let history = (0..<10).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, content: String(page.prefix(1500))) }
        let messages = history + [
            ChatMessage(role: .user, content: "And now?"),
            ChatMessage(role: .tool, content: page)
        ]
        let fitted = ToolResultFitting.fitted(messages, promptTokens: 100, window: 4096)
        XCTAssertGreaterThan(TokenEstimator.estimate(fitted.last?.content ?? ""), 1500)
        XCTAssertEqual(fitted.dropLast().map(\.content), messages.dropLast().map(\.content))
    }

    func testManyToolsForASmallWindowAreNoted() {
        XCTAssertNil(ToolResultFitting.toolsNote(count: 3, tokens: 400, window: 4096, backend: .ollama))
        XCTAssertNil(ToolResultFitting.toolsNote(count: 40, tokens: 8000, window: 4096, backend: .openAICompatible, isWindowKnown: false))
        XCTAssertTrue(ToolResultFitting.toolsNote(count: 40, tokens: 8000, window: 8192, backend: .openAICompatible)?.contains("in its server") ?? false)
        let note = ToolResultFitting.toolsNote(count: 40, tokens: 8000, window: 4096, backend: .ollama)
        XCTAssertTrue(note?.contains("40 tools") ?? false)
        XCTAssertTrue(note?.contains("8K of the 4K") ?? false)
        XCTAssertNotNil(
            ToolResultFitting.toolsNote(count: 20, tokens: AppleIntelligence.contextWindow * 2 / 3, window: 32_768_000, backend: .appleFoundationModels),
            "Apple's model has a size of its own whatever the setting"
        )
    }

    func testTextWithoutSpacesIsCutToo() {
        let clipped = ToolResultFitting.clipped(String(repeating: "漢字", count: 30_000), toTokens: 500)
        XCTAssertLessThan(clipped.count, 700)
    }
}
