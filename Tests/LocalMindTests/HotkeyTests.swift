//
//  HotkeyTests.swift
//  LocalMindTests
//
//  Which key combinations can be the global shortcut, and how they read.
//

import XCTest
import Carbon
@testable import LocalMind

final class HotkeyTests: XCTestCase {

    private let space: UInt32 = 49
    private let keyA: UInt32 = 0
    private let f5: UInt32 = 96

    func testNeedsACommandLikeModifier() {
        XCTAssertTrue(HotkeyManager.isUsableShortcut(keyCode: space, modifiers: UInt32(optionKey)))
        XCTAssertTrue(HotkeyManager.isUsableShortcut(keyCode: keyA, modifiers: UInt32(cmdKey) | UInt32(shiftKey)))
        XCTAssertTrue(HotkeyManager.isUsableShortcut(keyCode: keyA, modifiers: UInt32(controlKey)))
    }

    func testShiftAloneOrNothingIsRefused() {
        // ⇧A is a capital A: as a global shortcut it would eat typing everywhere.
        XCTAssertFalse(HotkeyManager.isUsableShortcut(keyCode: keyA, modifiers: UInt32(shiftKey)))
        XCTAssertFalse(HotkeyManager.isUsableShortcut(keyCode: space, modifiers: 0))
    }

    func testAFunctionKeyNeedsNoModifier() {
        XCTAssertTrue(HotkeyManager.isUsableShortcut(keyCode: f5, modifiers: 0))
    }

    func testDescriptions() {
        XCTAssertEqual(HotkeyManager.describe(keyCode: space, modifiers: UInt32(optionKey)), "⌥ Space")
        XCTAssertEqual(HotkeyManager.describe(keyCode: keyA, modifiers: UInt32(cmdKey) | UInt32(shiftKey)), "⇧ ⌘ A")
        XCTAssertEqual(HotkeyManager.describe(keyCode: f5, modifiers: 0), "F5")
        XCTAssertEqual(HotkeyManager.describe(keyCode: 50, modifiers: UInt32(controlKey)), "⌃ `")
        XCTAssertEqual(HotkeyManager.describe(keyCode: 105, modifiers: 0), "F13")
    }
}
