//
//  SpotlightChatsTests.swift
//  LocalMindTests
//

import CoreSpotlight
import XCTest
@testable import LocalMind

@MainActor
final class SpotlightChatsTests: XCTestCase {

    private func chat(_ title: String, _ words: String) -> Conversation {
        Conversation(title: title, messages: [ChatMessage(role: .user, content: "Where?"),
                                              ChatMessage(role: .assistant, content: words)])
    }

    func testOnlyWhatChangedIsSent() {
        let a = UUID(), b = UUID(), c = UUID()
        let (changed, gone) = SpotlightChats.changes(from: [a: "1", b: "1"], to: [b: "2", c: "1"])
        XCTAssertEqual(changed, [b, c])
        XCTAssertEqual(gone, [a])
        let none = SpotlightChats.changes(from: [a: "1"], to: [a: "1"])
        XCTAssertTrue(none.changed.isEmpty && none.gone.isEmpty)
    }

    func testARenameOrATagChangesTheMark() {
        var trip = chat("Trip", "Lisbon.")
        let before = SpotlightChats.mark(of: trip)
        XCTAssertEqual(before, SpotlightChats.mark(of: trip))
        trip.title = "Holiday"
        let renamed = SpotlightChats.mark(of: trip)
        XCTAssertNotEqual(before, renamed)
        trip.tags = ["travel"]
        XCTAssertNotEqual(renamed, SpotlightChats.mark(of: trip))
    }

    func testAnItemReadsAsTheChatDoes() {
        let trip = chat("Trip", "<think>Hm, walrus.</think>**Lisbon**, in May.")
        let item = SpotlightChats.item(for: trip)
        XCTAssertEqual(item.uniqueIdentifier, trip.id.uuidString)
        XCTAssertEqual(item.attributeSet.title, "Trip")
        XCTAssertEqual(item.attributeSet.contentDescription, "Lisbon, in May.")
        XCTAssertEqual(item.attributeSet.textContent, "Where?\nLisbon, in May.")
        XCTAssertEqual(item.expirationDate, .distantFuture)
    }

    func testAClickedResultNamesItsChat() {
        let id = UUID()
        let clicked = NSUserActivity(activityType: CSSearchableItemActionType)
        clicked.userInfo = [CSSearchableItemActivityIdentifier: id.uuidString]
        XCTAssertEqual(SpotlightChats.chat(in: clicked), id)
        XCTAssertNil(SpotlightChats.chat(in: NSUserActivity(activityType: "other")))
    }
}
