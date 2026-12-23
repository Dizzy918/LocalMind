//
//  IntentFilesTests.swift
//  LocalMindTests
//
//  Files handed over by a shortcut.
//

import AppIntents
import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import LocalMind

@MainActor
final class IntentFilesTests: XCTestCase {
    func testDocumentsAreReadAndPicturesLookedAt() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try "# Lease\nThe rent is due on the 5th.".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }

        let read = try await IntentFileReader.read([
            IntentFile(fileURL: url),
            // Made by the shortcut itself: words with no file behind them.
            IntentFile(data: Data("Buy milk.".utf8), filename: "Note", type: .plainText),
            IntentFile(data: try XCTUnwrap(image.tiffRepresentation), filename: "red.tiff", type: .tiff)
        ])
        XCTAssertEqual(read.attachments.map(\.name), [url.lastPathComponent, "Note"])
        XCTAssertTrue(try XCTUnwrap(read.attachments.first).text.contains("due on the 5th"))
        XCTAssertEqual(read.attachments.last?.text, "Buy milk.")
        XCTAssertEqual(read.pictures.count, 1)
    }

    func testAFileThatCantBeReadSaysWhich() async {
        do {
            _ = try await IntentFileReader.read([IntentFile(data: Data([0, 1, 2, 0]), filename: "thing.bin", type: .data)])
            XCTFail("nothing to read in it")
        } catch AutomationIntentError.couldNotRead(let name, _) {
            XCTAssertEqual(name, "thing.bin")
        } catch {
            XCTFail("\(error)")
        }
    }

    /// A name with a path in it doesn't put the copy somewhere else.
    func testACopyStaysInItsFolder() async throws {
        var place: URL?
        try await IntentFileReader.onDisk(IntentFile(data: Data("x".utf8), filename: "../../escape.txt", type: .plainText)) { place = $0 }
        let copy = try XCTUnwrap(place)
        XCTAssertEqual(copy.lastPathComponent, "escape.txt")
        XCTAssertTrue(copy.deletingLastPathComponent().lastPathComponent.hasPrefix("shortcut-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "it's gone once it's read")
    }
}
