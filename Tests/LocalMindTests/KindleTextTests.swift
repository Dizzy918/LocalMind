import XCTest
@testable import LocalMind

final class KindleTextTests: XCTestCase {
    private func big16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    private func big32(_ value: Int) -> [UInt8] { big16(value >> 16) + big16(value & 0xFFFF) }

    /// A Palm database with a book's first record, its text and what follows.
    private func book(compression: Int, text: [[UInt8]], others: [[UInt8]] = [], lock: Int = 0, trailers: Int = 0) -> Data {
        var head = [UInt8](repeating: 0, count: 248)
        func put(_ bytes: [UInt8], at place: Int) { head.replaceSubrange(place..<(place + bytes.count), with: bytes) }
        put(big16(compression), at: 0)
        put(big32(100_000), at: 4)
        put(big16(text.count), at: 8)
        put(big16(lock), at: 12)
        put(Array("MOBI".utf8), at: 16)
        put(big32(232), at: 20)
        put(big32(65_001), at: 28)
        put(big32(6), at: 36)
        put(big32(text.count + 1), at: 112)
        put(big32(others.count), at: 116)
        put(big16(trailers), at: 242)
        let records = [head] + text + others
        var file = [UInt8](repeating: 0, count: 60)
        file += Array("BOOKMOBI".utf8)
        file += [UInt8](repeating: 0, count: 8)
        file += big16(records.count)
        var place = 78 + records.count * 8
        for record in records {
            file += big32(place) + [0, 0, 0, 0]
            place += record.count
        }
        for record in records { file += record }
        return Data(file)
    }

    func testABookAsItIs() {
        XCTAssertEqual(KindleText.page(book(compression: 1, text: [Array("<p>Здрав".utf8), Array("ей!</p>".utf8)])), "<p>Здравей!</p>")
        // Two trailers: the start of a letter, and three bytes for an index.
        var trailed: [UInt8] = Array("<p>One".utf8)
        trailed += [0xD0, 0x01, 7, 7, 0x83]
        var second: [UInt8] = Array(" two</p>".utf8)
        second += [0, 0x81]
        XCTAssertEqual(KindleText.page(book(compression: 1, text: [trailed, second], trailers: 3)), "<p>One two</p>")
    }

    func testWhatIsRepeatedIsReadBack() {
        // A space and a letter in one byte, five letters from eight back, and
        // two bytes as they are.
        var packed: [UInt8] = Array("the".utf8)
        packed.append(0x80 ^ 0x73)
        packed += Array("ea".utf8)
        packed.append(0x80 ^ 0x74)
        packed += [0x80, 0x42]
        packed += [2, 0xD0, 0x96]
        XCTAssertEqual(KindleText.page(book(compression: 2, text: [packed])), "the sea the seЖ")
        XCTAssertEqual(KindleText.page(book(compression: 2, text: [[0x61, 0x80, 0x90, 0x80]])), "a")
    }

    func testPhrasesAreReadBack() {
        // Every code is a byte, for the phrase that is as far from the end.
        var codes: [UInt8] = Array("HUFF".utf8)
        for number in [24, 24, 24 + 1_024, 0, 0] { codes += big32(number) }
        for _ in 0..<256 { codes += big32(255 << 8 | 0x80 | 8) }
        codes += [UInt8](repeating: 0, count: 256)
        let phrases: [([UInt8], Bool)] = [(Array("the ".utf8), true), (Array("sea ".utf8), true), ([255, 254], false), ([252], false)]
        var list: [UInt8] = Array("CDIC".utf8)
        for number in [16, phrases.count, 2] { list += big32(number) }
        var place = phrases.count * 2
        for (bytes, _) in phrases {
            list += big16(place)
            place += 2 + bytes.count
        }
        for (bytes, isPlain) in phrases {
            list += big16(bytes.count | (isPlain ? 0x8000 : 0))
            list += bytes
        }
        let packed: [UInt8] = [255, 254, 253, 253, 252]
        XCTAssertEqual(KindleText.page(book(compression: 17_480, text: [packed], others: [codes, list])), "the sea the sea the sea ")
    }

    func testALockedOneIsntOpened() {
        let locked = book(compression: 1, text: [Array("x".utf8)], lock: 2)
        XCTAssertNil(KindleText.page(locked))
        XCTAssertTrue(KindleText.isLocked(locked))
        XCTAssertFalse(KindleText.isLocked(book(compression: 1, text: [Array("x".utf8)])))
        for other in [Data(), Data("BOOKMOBI".utf8), Data(count: 200), Data(book(compression: 2, text: [[1, 2, 3]]).prefix(100))] {
            XCTAssertNil(KindleText.page(other))
            XCTAssertFalse(KindleText.isLocked(other))
        }
    }
}
