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
    private var scheduled: [Date] = []
    private var cancelled: [UUID] = []
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        testDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindFocusTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        dataStore = DataStore(baseDirectoryOverride: testDir)
        model = FocusTimerModel()
        scheduled = []
        cancelled = []
        model.alerts = .init(
            schedule: { [unowned self] _, end in self.scheduled.append(end) },
            cancel: { [unowned self] session in self.cancelled.append(session.id) }
        )
    }

    override func tearDown() {
        model.finish(completed: false)
        try? FileManager.default.removeItem(at: testDir)
        model = nil
        dataStore = nil
        super.tearDown()
    }

    func testSessionsKeepToTheirProfile() {
        let alice = UUID(), bob = UUID()
        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        model.start(minutes: 25, goal: "Alice's report", dataStore: dataStore, at: start)
        model.finish(completed: true, at: start.addingTimeInterval(60))
        XCTAssertEqual(dataStore.focusSessionsForActiveProfile.map(\.aiGeneratedGoal), ["Alice's report"])

        dataStore.defaults.set(bob.uuidString, forKey: "activeProfileID")
        XCTAssertTrue(dataStore.focusSessionsForActiveProfile.isEmpty, "Bob doesn't see Alice's sessions")

        NotificationCenter.default.post(name: .profileDeleted, object: alice)
        XCTAssertTrue(dataStore.focusSessions.isEmpty, "they go with her profile")
    }

    func testSigningOutStopsTheProfilesSession() {
        let alice = UUID()
        dataStore.defaults.set(alice.uuidString, forKey: "activeProfileID")
        model.start(minutes: 25, goal: "Alice's report", dataStore: dataStore, at: start)

        NotificationCenter.default.post(name: .profileSignedOut, object: UUID())
        XCTAssertTrue(model.isActive, "another profile signing out changes nothing")

        NotificationCenter.default.post(name: .profileSignedOut, object: alice)
        XCTAssertFalse(model.isActive)
        XCTAssertEqual(dataStore.focusSessions.first?.wasCompleted, false, "saved as stopped early")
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
        // The alert is booked for the end time when the session starts.
        XCTAssertEqual(scheduled, [start.addingTimeInterval(25 * 60)])
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testRunningToTheEndSavesACompletedSession() throws {
        model.start(minutes: 25, goal: "Write the report", dataStore: dataStore, at: start)
        model.tick(at: start.addingTimeInterval(25 * 60 + 1))

        XCTAssertFalse(model.isActive)
        let saved = try XCTUnwrap(dataStore.focusSessions.first)
        XCTAssertTrue(saved.wasCompleted)
        XCTAssertEqual(saved.aiGeneratedGoal, "Write the report")
        XCTAssertEqual(saved.durationMinutes, 25)
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testASessionThatEndedDuringSleepIsDatedWhenItEnded() throws {
        model.start(minutes: 25, goal: "", dataStore: dataStore, at: start)
        model.tick(at: start.addingTimeInterval(8 * 3600))
        let saved = try XCTUnwrap(dataStore.focusSessions.first)
        XCTAssertTrue(saved.wasCompleted)
        XCTAssertEqual(saved.completedAt, start.addingTimeInterval(25 * 60))
    }

    func testStoppingEarlySavesAnUnfinishedSessionWithoutNotifying() throws {
        model.start(minutes: 45, goal: "", dataStore: dataStore, at: start)
        model.finish(completed: false, at: start.addingTimeInterval(60))

        XCTAssertFalse(model.isActive)
        XCTAssertEqual(model.remainingSeconds, 0)
        let saved = try XCTUnwrap(dataStore.focusSessions.first)
        XCTAssertFalse(saved.wasCompleted)
        XCTAssertEqual(cancelled, [saved.id])
    }

    func testStartingOverTakesBackTheFirstSessionsAlert() {
        model.start(minutes: 25, goal: "", dataStore: dataStore, at: start)
        let first = model.session?.id
        model.start(minutes: 50, goal: "", dataStore: dataStore, at: start.addingTimeInterval(60))
        XCTAssertEqual(cancelled, [first].compactMap { $0 })
        XCTAssertEqual(scheduled.last, start.addingTimeInterval(60 + 50 * 60))
    }

    func testPausingStopsTheClockAndItsAlert() throws {
        model.start(minutes: 25, goal: "Report", dataStore: dataStore, at: start)
        XCTAssertEqual(model.minutesLeft, 25)
        model.pause(at: start.addingTimeInterval(600))
        XCTAssertTrue(model.isPaused)
        XCTAssertEqual(model.countdown, "15:00")
        XCTAssertEqual(cancelled.count, 1)
        // However long it lies there.
        model.tick(at: start.addingTimeInterval(7200))
        XCTAssertEqual(model.countdown, "15:00")
        XCTAssertTrue(model.isActive)

        model.resume(at: start.addingTimeInterval(7200))
        XCTAssertEqual(scheduled.last, start.addingTimeInterval(7200 + 900))
        XCTAssertNotNil(model.session?.alertID, "its alert isn't the one just taken back")
        model.tick(at: start.addingTimeInterval(7200 + 900))
        XCTAssertFalse(model.isActive)
        XCTAssertNil(model.minutesLeft)
        XCTAssertEqual(try XCTUnwrap(dataStore.focusSessions.first).wasCompleted, true)
    }

    func testAPausedSessionCanBeStopped() throws {
        model.start(minutes: 25, goal: "", dataStore: dataStore, at: start)
        model.pause(at: start.addingTimeInterval(60))
        model.finish(completed: false, at: start.addingTimeInterval(120))
        XCTAssertFalse(model.isPaused)
        XCTAssertEqual(try XCTUnwrap(dataStore.focusSessions.first).wasCompleted, false)
        model.resume()
        XCTAssertFalse(model.isActive, "there's nothing to go on with")
    }

    func testABreakIsOfferedAfterASessionAndNotKept() {
        model.start(minutes: 25, goal: "", dataStore: dataStore, at: start)
        XCTAssertNil(model.breakOffered(at: start))
        let end = start.addingTimeInterval(25 * 60)
        model.tick(at: end)
        XCTAssertEqual(model.breakOffered(at: end), 5)
        XCTAssertNil(model.breakOffered(at: end.addingTimeInterval(3600)), "an hour later is too late")

        model.startBreak(minutes: 5, dataStore: dataStore, at: end)
        XCTAssertTrue(model.isBreak)
        model.tick(at: end.addingTimeInterval(300))
        XCTAssertFalse(model.isActive)
        XCTAssertFalse(model.isBreak)
        XCTAssertNil(model.breakOffered(at: end.addingTimeInterval(300)), "no break after a break")
        XCTAssertEqual(dataStore.focusSessions.count, 1)
    }

    func testNoBreakAfterStoppingEarly() {
        model.start(minutes: 60, goal: "", dataStore: dataStore, at: start)
        model.finish(completed: false, at: start.addingTimeInterval(60))
        XCTAssertNil(model.breakOffered(at: start.addingTimeInterval(60)))
    }

    func testFinishingWithNothingRunningSavesNothing() {
        model.finish(completed: true)
        XCTAssertTrue(dataStore.focusSessions.isEmpty)
        XCTAssertTrue(cancelled.isEmpty)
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
