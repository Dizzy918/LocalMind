//
//  ReadingAlongTests.swift
//  LocalMindTests
//
//  Reading an answer aloud while it's still coming in.
//

import AVFoundation
import XCTest
@testable import LocalMind

@MainActor
final class ReadingAlongTests: XCTestCase {
    private var said: [AVSpeechUtterance] = []
    private var words: [String] { said.map(\.speechString) }

    private func makeVoice() -> VoiceManager {
        said = []
        let voice = VoiceManager()
        voice.speaker = { [weak self] in self?.said.append($0) }
        voice.startFollowing()
        return voice
    }

    /// It looks at the text a few times a second.
    private func wait() async throws { try await Task.sleep(for: .milliseconds(250)) }

    func testTheFirstSentenceIsReadBeforeTheAnswerIsDone() async throws {
        let voice = makeVoice()
        voice.follow("<think>Hm. Let me see. Yes.</think>", isWhole: false)
        XCTAssertFalse(voice.isSpeaking, "thinking isn't read")
        try await wait()
        voice.follow("<think>Hm.</think>Paris is the capital of France. It ha", isWhole: false)
        XCTAssertEqual(words, ["Paris is the capital of France."])
        XCTAssertTrue(voice.isSpeaking)

        // The voice is done before the model: more is coming, so it's still
        // speaking, and Voice Mode doesn't start listening.
        voice.utteranceEnded(ObjectIdentifier(said[0]))
        XCTAssertTrue(voice.isSpeaking)

        voice.follow("Paris is the capital of France. It has **two** million people.", isWhole: true)
        XCTAssertEqual(words.last, "It has two million people.")
        voice.utteranceEnded(ObjectIdentifier(said[1]))
        XCTAssertFalse(voice.isSpeaking)
    }

    func testStoppingSilencesTheRestOfThatAnswerOnly() async throws {
        let voice = makeVoice()
        voice.follow("Paris is the capital of France. It ha", isWhole: false)
        voice.stopSpeaking()
        XCTAssertFalse(voice.isSpeaking)
        try await wait()
        voice.follow("Paris is the capital of France. It has people. An", isWhole: false)
        voice.follow("Paris is the capital of France. It has people. And more.", isWhole: true)
        XCTAssertEqual(said.count, 1)
        XCTAssertFalse(voice.isSpeaking)

        voice.follow("The next answer.", isWhole: true)
        XCTAssertEqual(words.last, "The next answer.")
        XCTAssertTrue(voice.isSpeaking)
    }

    func testAnAnswerThatNeverFinishesLetsGo() {
        let voice = makeVoice()
        voice.follow("Paris is the capital of France. It ha", isWhole: false)
        voice.utteranceEnded(ObjectIdentifier(said[0]))
        XCTAssertTrue(voice.isSpeaking)
        voice.stopFollowing()
        XCTAssertFalse(voice.isSpeaking)
    }

    func testReadAloudOnAnAnswerComingInGoesOnToItsEnd() {
        let voice = makeVoice()
        voice.readAlong("Paris is the capital of France. It ha")
        XCTAssertEqual(words, ["Paris is the capital of France."])
        XCTAssertTrue(voice.isReadingAlong)
        voice.follow("Paris is the capital of France. It has people.", isWhole: true)
        XCTAssertEqual(words.last, "It has people.")
        XCTAssertFalse(voice.isReadingAlong)
    }

    func testAMessageReadAloudIsOneThatCanBeStopped() {
        let voice = makeVoice()
        voice.speak(text: "One thing. Another.")
        XCTAssertEqual(words, ["One thing. Another."])
        XCTAssertTrue(voice.isSpeaking)
        voice.stopSpeaking()
        XCTAssertFalse(voice.isSpeaking)
        voice.utteranceEnded(ObjectIdentifier(said[0]))
        XCTAssertFalse(voice.isSpeaking)
    }

    /// A question asked while the last answer is read doesn't wait for it.
    func testANewAnswerTakesOverFromTheOneBeingRead() async throws {
        let voice = makeVoice()
        voice.speak(text: "An old answer, a long one.")
        voice.startFollowing()
        voice.follow("Here is the newest answer of all. An", isWhole: false)
        XCTAssertEqual(words.last, "Here is the newest answer of all.")
        voice.utteranceEnded(ObjectIdentifier(said[0]))
        voice.utteranceEnded(ObjectIdentifier(said[1]))
        XCTAssertTrue(voice.isSpeaking, "the rest is still to come")
        voice.follow("Here is the newest answer of all.", isWhole: true)
        XCTAssertFalse(voice.isSpeaking)
    }
}
