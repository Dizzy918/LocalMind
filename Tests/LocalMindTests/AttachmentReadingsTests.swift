//
//  AttachmentReadingsTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

@MainActor
final class AttachmentReadingsTests: XCTestCase {
    private func settle(_ readings: AttachmentReadings, after count: Int) async {
        for _ in 0..<200 where readings.finished < count { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(readings.finished, count)
    }

    /// The chat's view goes when another chat is opened; what's read for it
    /// is there when it's opened again.
    func testWhatIsReadWaitsForItsChat() async {
        let chat = UUID()
        do {
            let readings = AttachmentReadings.of(chat)
            readings.read("memo.m4a", isRecording: true) { progress in
                progress(0.4)
                readings.add(ComposerAttachment(name: "memo.m4a", fullText: "Buy milk."))
                return true
            }
            readings.sendsWhenRead = true
            XCTAssertEqual(readings.waiting.map(\.name), ["memo.m4a"])
        }
        let again = AttachmentReadings.of(chat)
        await settle(again, after: 1)
        XCTAssertTrue(again.waiting.isEmpty)
        XCTAssertTrue(again.sendsWhenRead)
        XCTAssertEqual(again.takeArrived().map(\.text), ["Buy milk."])
        XCTAssertTrue(again.takeArrived().isEmpty)
        XCTAssertTrue(AttachmentReadings.of(UUID()).waiting.isEmpty)
    }

    /// Without the file it was waiting for, a message isn't sent.
    func testAMessageStaysWhenItsFileCantBeReadOrIsCalledOff() async throws {
        let readings = AttachmentReadings.of(UUID())
        readings.read("locked.pdf") { _ in false }
        readings.sendsWhenRead = true
        await settle(readings, after: 1)
        XCTAssertFalse(readings.sendsWhenRead)

        readings.read("long.mov", isRecording: true) { _ in
            try? await Task.sleep(for: .seconds(30))
            return !Task.isCancelled
        }
        readings.sendsWhenRead = true
        let reading = try XCTUnwrap(readings.waiting.first)
        readings.callOff(reading)
        XCTAssertTrue(readings.waiting.isEmpty)
        XCTAssertFalse(readings.sendsWhenRead)
        XCTAssertTrue(reading.task.isCancelled)
        await reading.task.value
        XCTAssertEqual(readings.finished, 1, "nothing more comes of it")
    }

    func testARowSaysHowFarItIs() {
        var reading = AttachmentReadings.Reading(id: UUID(), name: "talk.m4a", isRecording: true, task: Task {})
        XCTAssertEqual(reading.label, "Listening to talk.m4a…")
        reading.fraction = 0.42
        XCTAssertTrue(reading.label.hasPrefix("Listening to talk.m4a… 42"), reading.label)
    }

    func testADeletedChatsFilesAreNoLongerRead() async throws {
        let chat = UUID()
        let readings = AttachmentReadings.of(chat)
        readings.read("long.mov", isRecording: true) { _ in
            try? await Task.sleep(for: .seconds(30))
            return true
        }
        let reading = try XCTUnwrap(readings.waiting.first)
        AttachmentReadings.forget([chat])
        XCTAssertTrue(reading.task.isCancelled)
        XCTAssertTrue(AttachmentReadings.of(chat).waiting.isEmpty)
    }
}
