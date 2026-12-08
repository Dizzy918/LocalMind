//
//  FocusTimerTests.swift
//  LocalMindTests
//
//  The focus session outlives its window and counts down from its end time.
//

import XCTest
@testable import LocalMind

@MainActor
final class FocusTimerModelTests: XCTestCase {

    private var testDir: URL!
    private var dataStore: DataStore!
    private var model: FocusTimerModel!
    private var completed: [FocusSession] = []
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindFocusTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
        model = FocusTimerModel()
        completed = []
        model.onComplete = { [unowned self] in self.completed.append($0) }
    }

    override func tearDown() {
        model.finish(completed: false)
        try? FileManager.default.removeItem(at: testDir)
        model = nil
        dataStore = nil
        super.tearDown()
    }

    func testCountsDownFromTheEndTime() {
        model.start(minutes: 25, goal: "Write the report", dataStore: dataStore, at: start)
        XCTAssertTrue(model.isActive)
        XCTAssertEqual(model.remainingSeconds, 25 * 60)

        // A Mac asleep for ten minutes comes back ten minutes further on,
        // not where it was when it slept.
        model.tick(at: start.addingTimeInterval(600))
        XCTAssertEqual(model.remainingSeconds, 15 * 60)
        XCTAssertEqual(model.progress, 0.4, accuracy: 0.001)
        XCTAssertTrue(completed.isEmpty)
    }

    func testRunningToTheEndSavesACompletedSession() throws {
        model.start(minutes: 25, goal: "Write the report", dataStore: dataStore, at: start)
        model.tick(at: start.addingTimeInterval(25 * 60 + 1))

        XCTAssertFalse(model.isActive)
        let saved = try XCTUnwrap(dataStore.focusSessions.first)
        XCTAssertTrue(saved.wasCompleted)
        XCTAssertEqual(saved.aiGeneratedGoal, "Write the report")
        XCTAssertEqual(saved.durationMinutes, 25)
        XCTAssertEqual(completed.map(\.id), [saved.id])
    }

    func testStoppingEarlySavesAnUnfinishedSessionWithoutNotifying() throws {
        model.start(minutes: 45, goal: "", dataStore: dataStore, at: start)
        model.finish(completed: false, at: start.addingTimeInterval(60))

        XCTAssertFalse(model.isActive)
        XCTAssertEqual(model.remainingSeconds, 0)
        let saved = try XCTUnwrap(dataStore.focusSessions.first)
        XCTAssertFalse(saved.wasCompleted)
        XCTAssertTrue(completed.isEmpty)
    }

    func testFinishingWithNothingRunningSavesNothing() {
        model.finish(completed: true)
        XCTAssertTrue(dataStore.focusSessions.isEmpty)
        XCTAssertTrue(completed.isEmpty)
    }
}

final class FocusGoalCleanupTests: XCTestCase {

    func testKeepsAPlainGoal() {
        XCTAssertEqual(FocusSession.cleanedGoal(from: "Draft the intro section."), "Draft the intro section.")
    }

    func testDropsQuotesLabelsAndEmphasis() {
        XCTAssertEqual(FocusSession.cleanedGoal(from: "\"Outline chapter two\""), "Outline chapter two")
        XCTAssertEqual(FocusSession.cleanedGoal(from: "**Goal:** Fix the login bug"), "Fix the login bug")
        XCTAssertEqual(FocusSession.cleanedGoal(from: "goal: “Reply to three emails”"), "Reply to three emails")
    }

    func testSkipsThinkingAndKeepsTheFirstLine() {
        let reply = "<think>They want something short.</think>\n\nWrite 500 words of the essay.\nGood luck!"
        XCTAssertEqual(FocusSession.cleanedGoal(from: reply), "Write 500 words of the essay.")
    }

    func testNothingUsableIsNil() {
        XCTAssertNil(FocusSession.cleanedGoal(from: "   \n\"\"  "))
        XCTAssertNil(FocusSession.cleanedGoal(from: "<think>hmm</think>"))
    }
}
