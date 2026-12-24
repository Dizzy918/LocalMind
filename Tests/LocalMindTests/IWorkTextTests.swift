//
//  IWorkTextTests.swift
//  LocalMindTests
//
//  Pages, Numbers and Keynote documents, put together here byte by byte the
//  way those apps store them.
//

import Foundation
import XCTest
@testable import LocalMind

final class IWorkTextTests: XCTestCase {
    // MARK: - Putting a document together

    private static func varint(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var rest = value
        while rest > 127 {
            bytes.append(UInt8(rest & 127) | 128)
            rest >>= 7
        }
        return bytes + [UInt8(rest)]
    }

    static func number(_ field: Int, _ value: Int) -> [UInt8] { varint(field << 3) + varint(value) }
    static func bytes(_ field: Int, _ value: [UInt8]) -> [UInt8] { varint(field << 3 | 2) + varint(value.count) + value }
    static func text(_ field: Int, _ value: String) -> [UInt8] { bytes(field, Array(value.utf8)) }
    static func reference(_ field: Int, _ id: Int) -> [UInt8] { bytes(field, number(1, id)) }

    /// An .iwa file with these objects in it, in Snappy blocks that repeat nothing.
    static func file(_ objects: [(id: Int, type: Int, message: [UInt8])]) -> Data {
        var content: [UInt8] = []
        for object in objects {
            let info = number(1, object.id) + bytes(2, number(1, object.type) + number(3, object.message.count))
            content += varint(info.count) + info + object.message
        }
        var result: [UInt8] = []
        for start in stride(from: 0, to: content.count, by: 50) {
            let part = Array(content[start..<min(start + 50, content.count)])
            let block = varint(part.count) + [UInt8(part.count - 1) << 2] + part
            result += [0, UInt8(block.count), 0, 0] + block
        }
        return Data(result)
    }

    /// Text with a table in it.
    static var letter: Data {
        var cells: [UInt8] = []
        var places: [UInt8] = []
        func add(_ cell: [UInt8]) {
            places += [UInt8(cells.count), 0]
            cells += cell
        }
        func string(_ key: UInt8) -> [UInt8] { [5, 3, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, key, 0, 0, 0] }
        // 1250 as a decimal of 128 bits: the digits, then the power of ten.
        func amount(_ digits: Int, tenths: Int) -> [UInt8] {
            var value = [UInt8](repeating: 0, count: 16)
            value[0] = UInt8(digits & 255)
            value[1] = UInt8(digits >> 8)
            let power = 0x1820 - tenths
            value[14] = UInt8(power & 127) << 1
            value[15] = UInt8(power >> 7)
            return [5, 2, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0] + value
        }
        func row(_ index: Int) -> [UInt8] {
            defer { cells = []; places = [] }
            return bytes(5, number(1, index) + bytes(6, cells) + bytes(7, places))
        }
        add(string(1)); add(string(2))
        var tile = row(0)
        add(string(3)); add(amount(12505, tenths: 1))
        tile += row(1)
        let strings = ["Item", "Cost", "Oak table"].enumerated().flatMap { bytes(3, number(1, $0.offset + 1) + text(3, $0.element)) }
        let store = bytes(3, bytes(1, number(1, 0) + reference(2, 23)) + number(2, 256)) + reference(4, 22)
        return file([
            (1, 10000, reference(4, 2)),
            (2, 2001, text(3, "Dear Ana,\nHere is the \u{1F600} quote:\n\u{FFFC}\nYours, Boris")
                + bytes(9, bytes(1, number(1, 32) + reference(2, 3)))),
            (3, 2003, reference(1, 20)),
            (20, 6007, bytes(1, reference(2, 21))),
            (21, 6001, bytes(4, store) + number(6, 2) + number(7, 2) + text(8, "Prices")),
            (22, 6005, strings),
            (23, 6002, tile)
        ])
    }

    /// Two slides, the second with speaker notes.
    static var deck: Data {
        file([
            (1, 1, reference(2, 2)),
            (2, 2, bytes(3, reference(2, 10) + reference(2, 11))),
            (10, 4, reference(2, 12)),
            (11, 4, reference(2, 13)),
            (12, 5, reference(5, 14)),
            (13, 5, reference(5, 15) + reference(27, 16)),
            (14, 7, bytes(1, reference(4, 17))),
            (15, 7, bytes(1, reference(4, 18))),
            (16, 15, reference(1, 19)),
            (17, 2001, text(3, "Our year")),
            (18, 2001, text(3, "Sales doubled")),
            (19, 2001, text(3, "Thank the Sofia team"))
        ])
    }

    // MARK: - Reading it

    func testTextAndTheTableInItAreRead() throws {
        let text = try XCTUnwrap(IWorkText.text(of: [Self.letter]))
        XCTAssertTrue(text.hasPrefix("Dear Ana,\nHere is the \u{1F600} quote:"), text)
        XCTAssertTrue(text.contains("Prices"), text)
        XCTAssertTrue(text.contains("Oak table"), text)
        XCTAssertTrue(text.contains("1250.5"), text)
        XCTAssertTrue(text.hasSuffix("Yours, Boris"), text)
    }

    func testSlidesComeWithTheirNotes() {
        XCTAssertEqual(
            IWorkText.text(of: [Self.deck], between: "\n---\n"),
            "Our year\n---\nSales doubled\n\nNotes: Thank the Sofia team"
        )
    }

    func testBlocksThatRepeatThemselvesAreUnpacked() {
        // "ab", then six bytes from two back.
        XCTAssertEqual(IWorkText.snappy([8, 1 << 2, 97, 98, 2 << 2 | 1, 2][...]), Array("abababab".utf8))
        // From before the beginning, longer than it says, or cut off.
        XCTAssertNil(IWorkText.snappy([8, 1 << 2, 97, 98, 2 << 2 | 1, 3][...]))
        XCTAssertNil(IWorkText.snappy([4, 1 << 2, 97, 98, 2 << 2 | 1, 2][...]))
        XCTAssertNil(IWorkText.snappy([8, 1 << 2, 97][...]))
    }

    func testDamagedDocumentsAreReadAsFarAsTheyGo() {
        for whole in [Self.letter, Self.deck] {
            for length in 0..<whole.count { _ = IWorkText.text(of: [whole.prefix(length)]) }
            for place in whole.indices {
                var damaged = whole
                damaged[place] ^= 0xFF
                _ = IWorkText.text(of: [damaged])
            }
        }
        // A tree of slides that has itself in it.
        let circle = Self.file([
            (1, 1, Self.reference(2, 2)), (2, 2, Self.bytes(3, Self.reference(1, 3))), (3, 4, Self.reference(1, 3) + Self.reference(1, 3))
        ])
        XCTAssertNil(IWorkText.text(of: [circle]))
        XCTAssertNil(IWorkText.text(of: []))
    }
}
