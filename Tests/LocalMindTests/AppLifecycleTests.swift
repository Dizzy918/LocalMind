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

    func testTheSavedFrameIsPutBack() {
        defaults.set("120 140 1100 780 0 0 2056 1290 ", forKey: MainWindowFrame.defaultsKey)
        let window = makeWindow()
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        XCTAssertEqual(window.frame.size, NSSize(width: 1100, height: 780))
    }

    func testResizingSavesTheFrame() {
        let window = makeWindow()
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        window.setFrame(NSRect(x: 50, y: 60, width: 1000, height: 700), display: false)
        let saved = defaults.string(forKey: MainWindowFrame.defaultsKey)
        XCTAssertNotNil(saved)
        let restored = makeWindow()
        restored.setFrame(from: saved ?? "")
        XCTAssertEqual(restored.frame.size, NSSize(width: 1000, height: 700))
    }

    func testWithNothingSavedTheWindowKeepsItsSize() {
        let window = makeWindow()
        let before = window.frame
        MainWindowFrame.adopt(window, defaults: defaults)
        settle()
        XCTAssertEqual(window.frame, before)
    }
}
