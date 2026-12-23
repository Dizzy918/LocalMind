//
//  RecordingTextTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class RecordingTextTests: XCTestCase {
    func testARecordingIsWrittenInParagraphsWithTheirTimes() {
        let text = RecordingText.written([
            .init(start: 0.4, end: 3, text: "Good morning."),
            .init(start: 3.5, end: 6, text: " Let's begin. "),
            .init(start: 6, end: 6.2, text: "  "),
            .init(start: 65, end: 70, text: "The budget."), // after a pause
            .init(start: 70, end: 111, text: "It's long."),
            .init(start: 111, end: 115, text: "Next topic."), // no pause, but a while
            .init(start: 3_725, end: 3_730, text: "Goodbye."),
        ])
        XCTAssertEqual(text, """
        [0:00] Good morning. Let's begin.

        [1:05] The budget. It's long.

        [1:51] Next topic.

        [1:02:05] Goodbye.
        """)
        XCTAssertEqual(RecordingText.written([]), "")
        XCTAssertEqual(RecordingText.clock(.nan), "0:00")
    }

    /// A watched folder of recordings would take hours to listen to: they're
    /// only read when they're picked themselves.
    func testRecordingsInAFolderAreLeftOut() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let memo = folder.appendingPathComponent("memo.M4A")
        try Data("no".utf8).write(to: memo)
        try Data("notes".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        XCTAssertTrue(RecordingText.isRecording(memo))
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [folder]).map(\.lastPathComponent), ["notes.txt"])
        XCTAssertEqual(DocumentImporter.collectSupportedFiles(from: [memo]).count, RecordingText.isAvailable ? 1 : 0)
    }

    func testAFileWithNoSoundHasNoText() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try Data("not a video".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let text = await DocumentImporter.extractTextInBackground(from: file)
        XCTAssertNil(text)
    }
}
