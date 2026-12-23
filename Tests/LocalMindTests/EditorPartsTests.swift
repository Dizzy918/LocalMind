import AppKit
import XCTest
@testable import LocalMind

final class EditorPartsTests: XCTestCase {
    /// Every icon offered exists on this Mac, and once.
    func testTheIconsOfferedExist() {
        for choice in IconPicker.choices {
            XCTAssertNotNil(NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil), choice.symbol)
        }
        XCTAssertEqual(Set(IconPicker.choices.map(\.symbol)).count, IconPicker.choices.count)
        XCTAssertEqual(Set(IconPicker.choices.map(\.name)).count, IconPicker.choices.count)
        XCTAssertTrue(IconPicker.choices.contains { $0.symbol == "hammer" }, "the one a new tool starts with")
    }
}
