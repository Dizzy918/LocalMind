//
//  KeepAwakeTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

@MainActor
final class KeepAwakeTests: XCTestCase {

    private func counted() -> (KeepAwake, () -> (held: Int, released: Int)) {
        var held = 0, released = 0
        let awake = KeepAwake(hold: { held += 1; return NSObject() }, release: { _ in released += 1 })
        return (awake, { (held, released) })
    }

    func testTheMacStaysAwakeUntilTheLastJobEnds() {
        let (awake, count) = counted()
        XCTAssertFalse(awake.isHolding)
        awake.jobStarted()
        awake.jobStarted()
        XCTAssertEqual(count().held, 1, "held once, however many jobs")
        awake.jobEnded()
        XCTAssertTrue(awake.isHolding)
        awake.jobEnded()
        XCTAssertFalse(awake.isHolding)
        XCTAssertEqual(count().released, 1)
        awake.jobEnded()
        awake.jobStarted()
        XCTAssertTrue(awake.isHolding, "one end too many doesn't count against the next job")
    }

    func testAJobWaitingForAnAnswerLetsTheMacSleep() {
        let (awake, _) = counted()
        awake.jobStarted()
        awake.startedWaitingForAnswer()
        XCTAssertFalse(awake.isHolding)
        awake.jobStarted()
        XCTAssertTrue(awake.isHolding, "another job is still working")
        awake.jobEnded()
        awake.gotAnswer()
        XCTAssertTrue(awake.isHolding)
        awake.jobEnded()
        XCTAssertFalse(awake.isHolding)
    }

    func testADownloadKeepsTheMacAwake() async {
        let (awake, _) = counted()
        let model = ModelPullModel(keepAwake: awake)
        let (stream, feed) = AsyncThrowingStream<OllamaPullProgress, Error>.makeStream()
        model.start("tiny", pull: { _ in stream }, refresh: {}, onFinished: {})
        XCTAssertTrue(awake.isHolding)
        model.cancel()
        feed.finish()
        let start = Date()
        while awake.isHolding, Date().timeIntervalSince(start) < 5 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(awake.isHolding)
    }
}
