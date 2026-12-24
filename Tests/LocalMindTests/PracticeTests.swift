import XCTest
@testable import LocalMind

final class PracticeTests: XCTestCase {
    func testThePartIsDescribed() {
        var practice = Practice(scene: .interview, about: "  Beekeeper\n", level: .tough)
        XCTAssertTrue(practice.canStart)
        XCTAssertTrue(practice.instructions.contains("applying for this job: Beekeeper."))
        XCTAssertTrue(practice.instructions.contains("hard to please"))
        XCTAssertTrue(practice.instructions.contains(Practice.hint) && practice.instructions.contains(Practice.feedback))
        XCTAssertEqual(practice.title, "Job Interview: Beekeeper")
        practice.about = " "
        XCTAssertFalse(practice.canStart)
        practice.scene = .language
        practice.language = "pt-PT"
        XCTAssertTrue(practice.canStart, "a chat about nothing much is practice too")
        XCTAssertTrue(practice.instructions.contains("Write only in European Portuguese") || practice.instructions.contains("Write only in Portuguese"))
    }

    func testItIsKnownByItsInstructions() {
        for scene in Practice.Scene.allCases {
            XCTAssertTrue(Practice.isPractice(Practice(scene: scene, about: "x").instructions))
        }
        XCTAssertFalse(Practice.isPractice(nil))
        XCTAssertFalse(Practice.isPractice("You are a pirate."))
    }

    func testWhatsOffered() {
        XCTAssertEqual(Practice.offers(after: [Practice.begin]), [Practice.hint])
        XCTAssertEqual(Practice.offers(after: [Practice.begin, "Hello"]), [Practice.hint, Practice.feedback])
        XCTAssertEqual(Practice.offers(after: [Practice.begin, "Hello", Practice.hint]), [Practice.feedback])
        XCTAssertEqual(Practice.offers(after: [Practice.begin, "Hello", Practice.feedback]), [Practice.onward])
    }
}
