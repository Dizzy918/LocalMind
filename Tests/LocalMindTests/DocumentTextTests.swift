import XCTest
@testable import LocalMind

final class DocumentTextTests: XCTestCase {

    func testFindsEveryMatchWhateverItsCaseAndAccents() {
        let text = "Café one. cafe two. CAFÉ three."
        let found = DocumentTextView.matches(of: "cafe", in: text)
        XCTAssertEqual(found.map { (text as NSString).substring(with: $0) }, ["Café", "cafe", "CAFÉ"])
        XCTAssertTrue(DocumentTextView.matches(of: "", in: text).isEmpty)
        XCTAssertTrue(DocumentTextView.matches(of: "tea", in: text).isEmpty)
        XCTAssertEqual(DocumentTextView.matches(of: "a", in: String(repeating: "a", count: 5000)).count, 1000)
    }

    func testCountsWords() {
        XCTAssertEqual(DocumentTextView.wordCount("One two, three.\n\nFour"), 4)
        XCTAssertEqual(DocumentTextView.wordCount(""), 0)
        XCTAssertGreaterThan(DocumentTextView.wordCount("今天天气很好"), 1)
    }
}
