import XCTest
@testable import LocalMind

final class GreetingTests: XCTestCase {
    func testTheGreetingFollowsTheClock() {
        XCTAssertEqual(Greeting.text(hour: 5, name: nil), "Good morning")
        XCTAssertEqual(Greeting.text(hour: 11, name: nil), "Good morning")
        XCTAssertEqual(Greeting.text(hour: 12, name: nil), "Good afternoon")
        XCTAssertEqual(Greeting.text(hour: 17, name: nil), "Good afternoon")
        XCTAssertEqual(Greeting.text(hour: 18, name: nil), "Good evening")
        XCTAssertEqual(Greeting.text(hour: 2, name: nil), "Good evening")
    }

    func testOnlyAFirstNameIsSaid() {
        XCTAssertEqual(Greeting.text(hour: 9, name: "Maria Petrova"), "Good morning, Maria")
        XCTAssertEqual(Greeting.text(hour: 9, name: " Zoë "), "Good morning, Zoë")
        for name in ["", "  ", "maria@example.com", "user123", "Dr. Weber", "Weber, Anna", "🙂"] {
            XCTAssertEqual(Greeting.text(hour: 9, name: name), "Good morning", name)
        }
    }
}
