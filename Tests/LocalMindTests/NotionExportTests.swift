import XCTest
@testable import LocalMind

final class NotionExportTests: XCTestCase {
    private let id = "0f3c5b1e9a7d4c2f8e6b1a2c3d4e5f60"

    func testNamesAreWithoutTheirIDs() {
        XCTAssertEqual(NotionExport.shown("Trips \(id)/Rome \(id).md"), "Trips/Rome.md")
        XCTAssertEqual(NotionExport.shown("Trips \(id)"), "Trips")
        XCTAssertEqual(NotionExport.shown("Costs \(id)_all.csv"), "Costs.csv")
        XCTAssertEqual(NotionExport.shown("notes/\(id).md"), "notes/\(id).md")
        XCTAssertEqual(NotionExport.shown("March 2026.csv"), "March 2026.csv")
    }

    func testADatabaseIsReadOnce() {
        let files = ["Costs \(id).csv", "Costs \(id)_all.csv", "Other \(id).csv", "a.csv", "a_all.csv"]
        XCTAssertEqual(NotionExport.leavingOutViews(files) { $0 }, ["Costs \(id)_all.csv", "Other \(id).csv", "a.csv", "a_all.csv"])
        XCTAssertEqual(NotionExport.leavingOutViews(["Costs \(id).csv"]) { $0 }, ["Costs \(id).csv"])
    }

    func testLinksToPagesAreTheirNames() {
        XCTAssertEqual(
            NotionExport.withoutPageLinks("See [Rome](Trips%20\(id)/Rome%20\(id).md) and [the map](https://example.com/a%20\(id).md)."),
            "See Rome and [the map](https://example.com/a%20\(id).md)."
        )
        XCTAssertEqual(NotionExport.withoutPageLinks("[a](b%20c.md)"), "[a](b%20c.md)")
    }
}
