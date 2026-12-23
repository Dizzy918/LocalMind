import AppKit
import XCTest
@testable import LocalMind

@MainActor
final class SelectedTextTests: XCTestCase {

    func testOnlyWordsOfTheMessageCount() {
        let message = ChatMessage(role: .assistant, content: "## Steps\n\n- Open the **first** file\n- Close it")
        XCTAssertEqual(SelectedText.part("Open the first file", of: message), "Open the first file")
        XCTAssertEqual(SelectedText.part("• Open the first file\n• Close", of: message), "• Open the first file\n• Close")
        XCTAssertNil(SelectedText.part("something else", of: message))
        XCTAssertNil(SelectedText.part("•", of: message))
        XCTAssertNil(SelectedText.part(nil, of: message))
    }

    func testReadsTheSelectionButNotTheMessageBoxs() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = view
        view.string = "One two three"
        view.isEditable = false
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 4, length: 4))
        XCTAssertEqual(SelectedText.current(in: window), "two")
        view.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertNil(SelectedText.current(in: window))
        view.setSelectedRange(NSRange(location: 4, length: 3))
        view.isEditable = true
        XCTAssertNil(SelectedText.current(in: window))
    }

    func testAQuoteOfSeveralLines() {
        XCTAssertEqual(ConversationExport.quote("One\n\nTwo"), "> One\n>\n> Two")
    }
}
