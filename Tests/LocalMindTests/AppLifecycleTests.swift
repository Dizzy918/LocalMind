//
//  AppLifecycleTests.swift
//  LocalMindTests
//

import AppKit
import XCTest
@testable import LocalMind

@MainActor
final class MainWindowFrameTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "MainWindowFrameTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        // The app hosting the suite is already tracking its own main window.
        MainWindowFrame.stopTracking()
    }

    override func tearDown() {
        MainWindowFrame.stopTracking()
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 632),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// The restore runs on the next turn of the main queue, after SwiftUI
    /// would have placed the window.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    func testTheSavedFrameIsPutBack() throws {
        // Saved on this machine's screen, at a size any screen fits — AppKit
        // shrinks a frame that doesn't (CI runners have small displays).
        let screen = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let saved = NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 700, height: 500)
        let descriptor = [saved.minX, saved.minY, saved.width, saved.height,
                          screen.minX, screen.minY, screen.width, screen.height]
            .map { String(Int($0)) }.joined(separator: " ") + " "
        defaults.set(descriptor, forKey: MainWindowFrame.defaultsKey)
        let window = makeWindow()
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        XCTAssertEqual(window.frame.size, NSSize(width: 700, height: 500))
    }

    func testResizingSavesTheFrame() {
        let window = makeWindow()
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        window.setFrame(NSRect(x: 50, y: 60, width: 720, height: 520), display: false)
        let saved = defaults.string(forKey: MainWindowFrame.defaultsKey)
        XCTAssertNotNil(saved)
        let restored = makeWindow()
        restored.setFrame(from: saved ?? "")
        XCTAssertEqual(restored.frame.size, NSSize(width: 720, height: 520))
    }

    func testWithNothingSavedTheWindowKeepsItsSize() {
        let window = makeWindow()
        let before = window.frame
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        XCTAssertEqual(window.frame, before)
    }
}
