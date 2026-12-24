//
//  OutlookTextTests.swift
//  LocalMindTests
//

import Foundation
import XCTest
@testable import LocalMind

final class OutlookTextTests: XCTestCase {
    private static func number(_ value: Int, _ count: Int) -> [UInt8] { CompoundFileTests.number(value, count) }

    private static func properties(_ values: [(Int, Int)], headerSize: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: headerSize)
        for (property, value) in values {
            bytes += number(3, 2)
            bytes += number(property, 2)
            bytes += number(0, 4)
            bytes += number(value, 8)
        }
        return bytes
    }

    static var message: Data {
        // 5 March 2024, 14:30, in tenths of microseconds since 1601.
        let minutes = (19_787 + 134_774) * 1_440 + 870
        let sent = minutes * 600_000_000
        return CompoundFileTests.container([
            ("__properties_version1.0", properties([(0x0039, sent), (0x3FFD, 1251)], headerSize: 32)),
            ("__substg1.0_0037001F", CompoundFileTests.wide("Offer for Мария")),
            // "Ана" in Windows-1251.
            ("__substg1.0_0C1A001E", [0xC0, 0xED, 0xE0]),
            ("__substg1.0_5D01001F", CompoundFileTests.wide("ana@example.com")),
            ("__substg1.0_1000001F", CompoundFileTests.wide("Hello,\r\n \r\n \r\nthe price is attached.\r\n")),
            ("__recip_version1.0_#00000000/__properties_version1.0", properties([(0x0C15, 1)], headerSize: 8)),
            ("__recip_version1.0_#00000000/__substg1.0_3001001F", CompoundFileTests.wide("Maria")),
            ("__recip_version1.0_#00000000/__substg1.0_3003001F", CompoundFileTests.wide("maria@example.com")),
            ("__recip_version1.0_#00000001/__properties_version1.0", properties([(0x0C15, 2)], headerSize: 8)),
            ("__recip_version1.0_#00000001/__substg1.0_3001001F", CompoundFileTests.wide("Boss")),
            ("__recip_version1.0_#00000001/__substg1.0_3003001F", CompoundFileTests.wide("/O=FIRM/CN=BOSS")),
            ("__attach_version1.0_#00000000/__substg1.0_3707001F", CompoundFileTests.wide("price.pdf")),
            ("__attach_version1.0_#00000000/__substg1.0_37010102", Array("%PDF".utf8))
        ])
    }

    func testAMessageReadsAsOneSavedFromMail() {
        XCTAssertEqual(OutlookText.text(Self.message, page: { $0 }, richText: { _ in nil }), """
        From: Ана <ana@example.com>
        To: Maria <maria@example.com>
        Cc: Boss
        Date: 2024-03-05 14:30 UTC
        Subject: Offer for Мария
        Attachments (not included here): price.pdf

        Hello,

        the price is attached.
        """)
    }

    func testItsAttachedFilesAreRead() throws {
        let text = try XCTUnwrap(OutlookText.text(Self.message, page: { $0 }, richText: { _ in nil }, readingFiles: { name, data in
            name + " starts with " + String(decoding: data, as: UTF8.self)
        }))
        XCTAssertTrue(text.contains("Attachments: price.pdf\n"), text)
        XCTAssertTrue(text.hasSuffix("Attached file price.pdf:\nprice.pdf starts with %PDF"), text)
    }

    func testAMessageWithOnlyAPageIsRead() {
        let page = CompoundFileTests.container([
            ("__properties_version1.0", Self.properties([(0x3FDE, 65001)], headerSize: 32)),
            ("__substg1.0_10130102", Array("<p>Grüße</p>".utf8))
        ])
        XCTAssertEqual(OutlookText.text(page, page: { "Page: " + $0 }, richText: { _ in nil }), "Page: <p>Grüße</p>")
    }

    /// The example in Microsoft's description of the format.
    func testSqueezedRichTextIsUnpacked() {
        let packed: [UInt8] = [
            0x2D, 0, 0, 0, 0x2B, 0, 0, 0, 0x4C, 0x5A, 0x46, 0x75, 0xF1, 0xC5, 0xC7, 0xA7, 0x03, 0, 0x0A, 0, 0x72, 0x63, 0x70, 0x67, 0x31, 0x32, 0x35,
            0x42, 0x32, 0x0A, 0xF3, 0x20, 0x68, 0x65, 0x6C, 0x09, 0, 0x20, 0x62, 0x77, 0x05, 0xB0, 0x6C, 0x64, 0x7D, 0x0A, 0x80, 0x0F, 0xA0
        ]
        XCTAssertEqual(
            OutlookText.unpackedRichText(packed).map { String(decoding: $0, as: UTF8.self) },
            "{\\rtf1\\ansi\\ansicpg1252\\pard hello world}\r\n"
        )
    }
}
