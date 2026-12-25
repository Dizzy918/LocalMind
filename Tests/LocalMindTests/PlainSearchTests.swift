import XCTest
@testable import LocalMind

final class PlainSearchTests: XCTestCase {
    func testAccentsAreFoundWithoutTypingThem() {
        for (term, text) in [
            ("cafe", "lunch at the café"), ("zurich", "Flug nach ZÜRICH"), ("resume", "My résumé."),
            ("cafe", "cafe\u{301} by the sea"), ("sao", "São Paulo"), ("dvorak", "Dvořák"), ("s 1", "Is 1 enough"),
            ("nino", "El Niño"), ("e", "É"), ("aab", "aaab")
        ] {
            XCTAssertEqual(PlainSearch.contains(term, in: text), true, "\(term) in \(text)")
            XCTAssertNotNil(PlainSearch.range(of: term, in: text), "\(term) in \(text)")
        }
    }

    func testOtherWordsAreNotFound() {
        for (term, text) in [("cafe", "caf"), ("cafe", ""), ("a", "日本語 🙂"), ("cafe", "ca fé")] {
            XCTAssertEqual(PlainSearch.contains(term, in: text), false, "\(term) in \(text)")
            XCTAssertNil(PlainSearch.range(of: term, in: text))
        }
    }

    func testAnAccentThatIsTypedIsMeant() {
        XCTAssertNil(PlainSearch.contains("café", in: "cafe"))
        XCTAssertNil(PlainSearch.range(of: "café", in: "cafe"))
        XCTAssertNil(PlainSearch.contains("", in: "cafe"))
    }
}
