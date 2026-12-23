import AppKit
import XCTest
@testable import LocalMind

@MainActor
final class KeyboardReturnTests: XCTestCase {
    /// The message box takes the keyboard back only from nothing: a field
    /// being typed in keeps it.
    func testTheKeyboardIsTakenBackOnlyWhenItsFree() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        XCTAssertTrue(KeyboardReturn.isFree(nil, in: window))
        XCTAssertTrue(KeyboardReturn.isFree(window, in: window))
        XCTAssertFalse(KeyboardReturn.isFree(NSTextView(), in: window))
        XCTAssertFalse(KeyboardReturn.isFree(NSButton(), in: window, choosesWithTab: true), "a button chosen with Tab stays chosen")
    }
}
