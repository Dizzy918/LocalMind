import XCTest
@testable import LocalMind

@MainActor
final class TranslationDeskTests: XCTestCase {
    func testALongTextGoesOnFromWhereItStopped() async throws {
        let saved = UserDefaults.standard.stringArray(forKey: "translationTargets")
        defer { UserDefaults.standard.set(saved, forKey: "translationTargets") }
        let mock = MockAIService()
        let manager = AIServiceManager()
        manager.setServiceForTesting(mock)
        let desk = TranslationDesk()
        desk.source = (1...400).map { "Paragraph \($0) tells of the bees and of the garden they live in." }.joined(separator: "\n\n")
        desk.choose("de")
        func settle() async throws {
            for _ in 0..<250 where desk.isTranslating { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(desk.isTranslating)
        }
        // The first part comes, and the second is empty.
        mock.scriptedRounds = [[.text("Eins.")], [.text(" ")]]
        desk.translate(with: manager)
        try await settle()
        XCTAssertNotNil(desk.failure)
        XCTAssertTrue(desk.canGoOn)
        XCTAssertEqual(desk.rest?.next, 1)
        let count = try XCTUnwrap(desk.rest?.parts.count)
        XCTAssertEqual(desk.result.trimmingCharacters(in: .whitespacesAndNewlines), "Eins.")

        // With what was corrected by hand.
        desk.result = desk.result.replacingOccurrences(of: "Eins", with: "Erstens")
        mock.chunks = ["Weiter."]
        desk.translate(with: manager, goingOn: true)
        try await settle()
        XCTAssertNil(desk.failure)
        XCTAssertFalse(desk.canGoOn)
        XCTAssertFalse(desk.isStale)
        XCTAssertTrue(desk.result.hasPrefix("Erstens."))
        XCTAssertEqual(desk.result.components(separatedBy: "Weiter.").count - 1, count - 1)

        // Another text has nothing to go on with.
        mock.scriptedRounds = [[.text("Eins.")], [.text(" ")]]
        desk.translate(with: manager)
        try await settle()
        XCTAssertTrue(desk.canGoOn)
        desk.source += " More."
        XCTAssertFalse(desk.canGoOn)
    }
}
