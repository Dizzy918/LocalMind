import XCTest
@testable import LocalMind

@MainActor
final class MeetingRecorderTests: XCTestCase {
    private final class FakeRecorder: SoundRecorder {
        var seconds: TimeInterval = 12
        var level = 0.5
        var isGoing = false
        func go() -> Bool { isGoing = true; return true }
        func hold() { isGoing = false }
        func finish() { isGoing = false }
    }

    private let profile = UUID()
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeRecorder(_ given: FakeRecorder? = nil, says text: String?) -> MeetingRecorder {
        let sound = given ?? FakeRecorder()
        let recorder = MeetingRecorder()
        recorder.folder = folder
        recorder.askForMicrophone = { true }
        recorder.makeRecorder = { try Data("sound".utf8).write(to: $0); return sound }
        recorder.write = { _, _ in text }
        recorder.ask = { _ in }
        return recorder
    }

    private func settle(_ recorder: MeetingRecorder) async throws {
        for _ in 0..<100 {
            if case .writing = recorder.phase { try await Task.sleep(for: .milliseconds(20)) } else { return }
        }
        XCTFail("it never finished writing")
    }

    private func waitingFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(profile.uuidString).path)) ?? [])
            .filter { $0.hasSuffix(".m4a") }
    }

    func testARecordingIsWrittenUpInANewChat() async throws {
        let recorder = makeRecorder(says: "[0:00] We open in March.")
        var chats: [Conversation] = []
        recorder.ask = { chats.append($0) }
        await recorder.start(for: profile)
        XCTAssertEqual(recorder.phase, .recording(isPaused: false))
        recorder.pauseOrGoOn()
        XCTAssertEqual(recorder.phase, .recording(isPaused: true))
        recorder.checkItGoesOn()
        XCTAssertEqual(recorder.phase, .recording(isPaused: true), "a pause isn't a lost microphone")
        recorder.pauseOrGoOn()
        recorder.stop()
        try await settle(recorder)
        XCTAssertEqual(recorder.phase, .idle)
        let question = try XCTUnwrap(chats.first?.messages.first)
        let parts = ComposerAttachment.split(question.content)
        XCTAssertEqual(parts.attachments.first?.text, "[0:00] We open in March.")
        XCTAssertEqual(parts.text, MeetingRecorder.request)
        XCTAssertNotNil(question.wholeReading)
        XCTAssertTrue(waitingFiles().isEmpty, "written up, it isn't offered again")
    }

    func testOneThatCouldNotBeWrittenDownIsKept() async throws {
        let recorder = makeRecorder(says: nil)
        await recorder.start(for: profile)
        recorder.stop()
        try await settle(recorder)
        guard case .waiting(let file, let reason) = recorder.phase else { return XCTFail("it should wait") }
        XCTAssertNotNil(reason)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        recorder.discard()
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertTrue(waitingFiles().isEmpty)
    }

    func testOneCutShortByQuittingIsFoundAgain() async throws {
        let recorder = makeRecorder(says: "Something.")
        await recorder.start(for: profile)
        NotificationCenter.default.post(name: .profileSignedOut, object: profile)
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertEqual(waitingFiles().count, 1)

        let next = makeRecorder(says: "Something.")
        next.lookForWaiting(for: UUID())
        XCTAssertEqual(next.phase, .idle, "it's nobody else's")
        next.lookForWaiting(for: profile)
        guard case .waiting(_, nil) = next.phase else { return XCTFail("it should be offered") }
    }

    func testALostMicrophoneEndsIt() async throws {
        let sound = FakeRecorder()
        let recorder = makeRecorder(sound, says: "As far as it got.")
        await recorder.start(for: profile)
        sound.isGoing = false
        recorder.checkItGoesOn()
        try await settle(recorder)
        XCTAssertEqual(recorder.phase, .idle)
    }

    func testWithoutTheMicrophoneItSaysSo() async {
        let recorder = makeRecorder(says: "")
        recorder.askForMicrophone = { false }
        await recorder.start(for: profile)
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertNotNil(recorder.problem)
    }

    func testAVeryLongMeetingIsNotCut() {
        let text = String(repeating: "word ", count: 40_000)
        let chat = MeetingRecorder.chat(about: text, named: "Recording")
        XCTAssertEqual(ComposerAttachment.split(chat.messages[0].content).attachments.first?.text, text)
    }

    func testTheNextMeetingIsRecordedWhileOneWaits() async throws {
        let recorder = makeRecorder(says: nil)
        await recorder.start(for: profile)
        recorder.stop()
        try await settle(recorder)
        guard case .waiting(let first, _) = recorder.phase else { return XCTFail("it should wait") }
        // Files are named by the second.
        try await Task.sleep(for: .seconds(1.1))
        await recorder.start(for: profile)
        XCTAssertEqual(recorder.phase, .recording(isPaused: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        recorder.discard()
        guard case .waiting(let again, _) = recorder.phase else { return XCTFail("the first is offered again") }
        XCTAssertEqual(again.lastPathComponent, first.lastPathComponent)
    }

    func testWhileOneIsWrittenDownItSaysWhyItCantRecord() async {
        let recorder = makeRecorder(says: nil)
        recorder.write = { _, _ in try? await Task.sleep(for: .seconds(5)); return nil }
        await recorder.start(for: profile)
        recorder.stop()
        await recorder.start(for: profile)
        XCTAssertEqual(recorder.phase, .writing(nil))
        XCTAssertNotNil(recorder.problem)
        recorder.stopWriting()
    }
}
