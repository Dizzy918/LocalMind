import XCTest
@testable import LocalMind

final class ChatPartTests: XCTestCase {
    func testAChatOpensAtItsEndAndGrowsUpwards() {
        var part = ChatPart()
        XCTAssertEqual(part.range(in: 100), 84..<100)
        part.goToLatest(of: 100)
        XCTAssertEqual(part.range(in: 100), 84..<100)
        XCTAssertEqual(part.range(in: 102), 84..<102, "new messages come below, none leaves above")
        part.addEarlier(in: 102)
        XCTAssertEqual(part.range(in: 102), 68..<102)
        for _ in 0..<10 { part.addEarlier(in: 102) }
        XCTAssertEqual(part.range(in: 102), 0..<102)
        XCTAssertFalse(part.hasEarlier(in: 102))
        part.goToLatest(of: 104)
        XCTAssertEqual(part.range(in: 104), 88..<104)
    }

    func testAShortChatIsAllThere() {
        var part = ChatPart()
        XCTAssertEqual(part.range(in: 0), 0..<0)
        XCTAssertEqual(part.range(in: 5), 0..<5)
        part.goToLatest(of: 5)
        XCTAssertEqual(part.range(in: 9), 0..<9)
        part.show(2, of: 9)
        XCTAssertFalse(part.hasLater)
    }

    func testGoingToAMessageFarAway() {
        var part = ChatPart()
        part.goToLatest(of: 100)
        part.show(90, of: 100)
        XCTAssertEqual(part.range(in: 100), 84..<100, "it's there already")
        part.show(20, of: 100)
        XCTAssertEqual(part.range(in: 100), 12..<36)
        XCTAssertTrue(part.hasLater)
        part.addLater(in: 100)
        XCTAssertEqual(part.range(in: 100), 12..<52)
        for _ in 0..<5 { part.addLater(in: 100) }
        XCTAssertFalse(part.hasLater)
        XCTAssertEqual(part.range(in: 100), 12..<100)
        part.show(3, of: 100)
        part.goToLatest(of: 100)
        XCTAssertEqual(part.range(in: 100), 84..<100)
    }

    func testDeletedMessages() {
        var part = ChatPart()
        part.goToLatest(of: 100)
        XCTAssertEqual(part.range(in: 90), 74..<90)
        XCTAssertEqual(part.range(in: 3), 0..<3)
        part.show(20, of: 100)
        XCTAssertEqual(part.range(in: 10), 0..<10)
    }
}
