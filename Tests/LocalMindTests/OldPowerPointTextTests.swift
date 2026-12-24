//
//  OldPowerPointTextTests.swift
//  LocalMindTests
//

import Foundation
import XCTest
@testable import LocalMind

final class OldPowerPointTextTests: XCTestCase {
    private static func number(_ value: Int, _ count: Int) -> [UInt8] { CompoundFileTests.number(value, count) }

    private static func record(_ type: Int, _ content: [UInt8], instance: Int = 0, isContainer: Bool = false) -> [UInt8] {
        var bytes = number(instance << 4 | (isContainer ? 0xF : 0), 2)
        bytes += number(type, 2)
        bytes += number(content.count, 4)
        return bytes + content
    }

    /// Two slides, stored the other way round, the second with notes and a
    /// text box, and an older version of the first that was saved before.
    static var deck: Data {
        func box(_ content: [UInt8]) -> [UInt8] { record(0x040C, record(0xF00D, content), isContainer: true) }
        func text(_ text: String, kind: Int = 4) -> [UInt8] { record(0x0F9F, number(kind, 4)) + record(0x0FA0, CompoundFileTests.wide(text)) }
        func slide(_ content: [UInt8], notes: Int = 0) -> [UInt8] {
            let about = [0, 0, 0, 0, notes, 0].flatMap { number($0, 4) }
            return record(0x03EE, record(0x03EF, about) + content, isContainer: true)
        }
        func listed(_ part: Int, id: Int) -> [UInt8] { record(0x03F3, [part, 0, 0, id, 0].flatMap { number($0, 4) }) }

        var bytes: [UInt8] = []
        func add(_ content: [UInt8]) -> Int {
            defer { bytes += content }
            return bytes.count
        }
        func save(_ places: [(part: Int, place: Int)], before: Int) -> Int {
            let directory = add(record(0x1772, places.flatMap { number(1 << 20 | $0.part, 4) + number($0.place, 4) }))
            return add(record(0x0FF5, [0, 0, before, directory, 1, 5, 0].flatMap { number($0, 4) }))
        }
        let second = add(slide(box(record(0x0F9E, number(0, 4))) + box(text("In a box\u{0B}of its own")), notes: 77))
        let old = add(slide(box(text("Before the change"))))
        let notes = add(record(0x03F0, box(text("*", kind: 4)) + box(text("Breathe", kind: 2)), isContainer: true))
        var slides = listed(2, id: 256)
        slides += listed(3, id: 257)
        slides += record(0x0F9F, number(0, 4))
        slides += record(0x0FA8, Array("Plans".utf8))
        var lists = record(0x0FF0, slides, isContainer: true)
        lists += record(0x0FF0, listed(4, id: 77), instance: 2, isContainer: true)
        let document = add(record(0x03E8, lists, isContainer: true))
        let firstSave = save([(1, document), (2, old), (3, second), (4, notes)], before: 0)
        let new = add(slide(box(text("Welcome"))))
        let lastSave = save([(2, new)], before: firstSave)
        return CompoundFileTests.container([
            ("PowerPoint Document", bytes),
            ("Current User", [0, 0xFF6, 20, 0xE391_C05F, lastSave].flatMap { number($0, 4) })
        ])
    }

    func testSlidesComeInOrderAsLastSaved() {
        XCTAssertEqual(
            OldPowerPointText.text(Self.deck, between: "\n---\n"),
            "Welcome\n---\nPlans\n\nIn a box\nof its own\n\nNotes: Breathe"
        )
        XCTAssertFalse(OldPowerPointText.isPasswordProtected(Self.deck))
        XCTAssertNil(OldPowerPointText.text(OldExcelTextTests.workbook))
    }
}
