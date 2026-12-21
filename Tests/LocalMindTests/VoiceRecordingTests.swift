//
//  VoiceRecordingTests.swift
//  LocalMindTests
//
//  Starting and stopping dictation around macOS's permission prompts.
//

import XCTest
@testable import LocalMind

@MainActor
final class VoiceRecordingTests: XCTestCase {

    func testStoppingWhileMacOSAsksKeepsTheMicrophoneClosed() async throws {
        let voice = VoiceManager()
        var answer: CheckedContinuation<Bool, Never>?
        let asked = expectation(description: "asked for permission")
        voice.permissionCheck = {
            await withCheckedContinuation { continuation in
                answer = continuation
                asked.fulfill()
            }
        }
        voice.toggleRecording()
        await fulfillment(of: [asked], timeout: 5)

        voice.stopRecording()
        answer?.resume(returning: true)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertFalse(voice.isRecording)
        XCTAssertNil(voice.errorMessage, "it shouldn't even have tried")
    }

    func testARefusalCanBeTriedAgain() async throws {
        let voice = VoiceManager()
        var asks = 0
        voice.permissionCheck = {
            asks += 1
            return false
        }
        voice.toggleRecording()
        try await Task.sleep(for: .milliseconds(100))
        voice.toggleRecording()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asks, 2)
        XCTAssertFalse(voice.isRecording)
    }
}
