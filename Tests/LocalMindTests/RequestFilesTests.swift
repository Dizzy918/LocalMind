//
//  RequestFilesTests.swift
//  LocalMindTests
//
//  Files that go with a request in the bubble, an agent team or a pipeline.
//

import XCTest
@testable import LocalMind

@MainActor
final class RequestFilesTests: XCTestCase {
    private let note = ComposerAttachment(name: "Note.txt", fullText: "Bring the keys.")

    func testTheFilesGoWithTheWords() {
        let files = RequestFiles(attachments: [note])
        let message = files.message(with: " What do I bring? ")
        let parts = ComposerAttachment.split(message)
        XCTAssertEqual(parts.text, "What do I bring?")
        XCTAssertEqual(parts.attachments.map(\.name), ["Note.txt"])

        files.removeAll()
        XCTAssertTrue(files.isEmpty)
        XCTAssertEqual(files.message(with: ""), "")
        files.images = [Data([1]), Data([2])]
        XCTAssertEqual(files.message(with: " "), "Please describe these images.")
        XCTAssertEqual(files.message(with: "Which is older?"), "Which is older?")
    }

    func testARequestWaitsForAFileStillBeingRead() async {
        let files = RequestFiles()
        XCTAssertTrue(files.readyToSend())
        let read = expectation(description: "read")
        files.readings.read("Note.txt") { _ in
            files.readings.add(self.note)
            Task { @MainActor in read.fulfill() }
            return true
        }
        XCTAssertFalse(files.readyToSend())
        XCTAssertFalse(files.settle(), "nothing has been read yet")
        await fulfillment(of: [read], timeout: 5)
        while !files.readings.waiting.isEmpty { await Task.yield() }
        XCTAssertTrue(files.settle(), "the request goes now")
        XCTAssertEqual(files.attachments.map(\.name), ["Note.txt"])
        XCTAssertFalse(files.settle(), "and only once")
    }

    func testATeamsChatKeepsThePictures() {
        let chat = AgentTeamView.conversation(
            question: "What is it?", images: [Data([1])],
            answers: [(agent: Agent(name: "Writer", systemPrompt: ""), text: "A cat.", details: AnswerDetails())],
            verdict: "", synthesis: ""
        )
        XCTAssertEqual(chat.messages.first?.images, [Data([1])])
    }
}
