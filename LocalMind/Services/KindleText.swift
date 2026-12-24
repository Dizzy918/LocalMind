import Foundation

/// The text of a Kindle book, .mobi, .azw or .azw3: a Palm database whose
/// first records hold a web page, packed with one of two compressions. One
/// bought from Amazon is locked, and isn't opened.
nonisolated enum KindleText {
    /// The book's page as its HTML; nil when it's locked or something else.
    static func page(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let records = records(of: bytes), let first = records.first, first.count > 16 else { return nil }
        let head = Array(bytes[first])
        let count = head.big16(8)
        // 0 is not locked. A book has more text than a record.
        guard head.big16(12) == 0, count > 0, count < records.count else { return nil }
        let isMobi = head.count > 36 && Array(head[16..<20]) == Array("MOBI".utf8)
        let headerLength = isMobi ? head.big32(20) : 0
        let trailers = headerLength >= 228 && head.count > 243 ? head.big16(242) : 0

        var text: [UInt8] = []
        let limit = min(head.big32(4) + 4_096, 200 << 20)
        var phrases: Phrases?
        if head.big16(0) == 17_480 {
            let start = head.big32(112)
            let length = head.big32(116)
            guard start > 0, length > 1, start + length <= records.count else { return nil }
            phrases = Phrases(records[start..<(start + length)].map { Array(bytes[$0]) })
            guard phrases != nil else { return nil }
        }
        for record in records[1...count] {
            if Task.isCancelled { return nil }
            let packed = withoutTrailers(bytes[record], flags: trailers)
            switch head.big16(0) {
            case 1: text += packed
            case 2: unpack(packed, onto: &text)
            case 17_480: phrases?.unpack(packed, onto: &text)
            default: return nil
            }
            if text.count > limit { break }
        }
        // In a newer book, its style sheets and drawings come after the text.
        if isMobi, head.big32(36) == 8, records.indices.contains(head.big32(192)) {
            let parts = Array(bytes[records[head.big32(192)]].prefix(20))
            let end = parts.big32(16)
            if parts.starts(with: Array("FDST".utf8)), end > 0, end < text.count { text.removeSubrange(end...) }
        }
        guard !text.isEmpty else { return nil }
        let isUnicode = isMobi && head.big32(28) == 65_001
        if isUnicode { return String(decoding: text, as: UTF8.self) }
        return String(data: Data(text), encoding: .windowsCP1252) ?? String(data: Data(text), encoding: .isoLatin1)
    }

    /// Whether it's a book from the Kindle shop, which only a Kindle opens.
    static func isLocked(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard let first = records(of: bytes)?.first, first.count > 16 else { return false }
        return Array(bytes[first].prefix(16)).big16(12) != 0
    }

    /// Where each record of the database is.
    private static func records(of bytes: [UInt8]) -> [Range<Int>]? {
        guard bytes.count > 100, ["BOOKMOBI", "TEXtREAd"].contains(String(decoding: bytes[60..<68], as: UTF8.self)) else { return nil }
        let count = bytes.big16(76)
        guard count > 1, 78 + count * 8 <= bytes.count else { return nil }
        let starts = (0..<count).map { bytes.big32(78 + $0 * 8) } + [bytes.count]
        guard zip(starts, starts.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        return zip(starts, starts.dropFirst()).map { $0..<$1 }
    }

    /// Each record ends with things that aren't text: the start of a letter
    /// that the next one begins with, and places for an index.
    private static func withoutTrailers(_ record: ArraySlice<UInt8>, flags: Int) -> [UInt8] {
        var end = record.endIndex
        for bit in 1..<16 where flags >> bit & 1 == 1 {
            // Its length, seven bits in a byte, read from the end.
            var size = 0
            var shift = 0
            var place = end - 1
            while place >= record.startIndex, shift < 28 {
                size |= Int(record[place] & 0x7F) << shift
                shift += 7
                if record[place] & 0x80 != 0 { break }
                place -= 1
            }
            end = max(record.startIndex, end - size)
        }
        if flags & 1 == 1, end > record.startIndex { end = max(record.startIndex, end - Int(record[end - 1] & 3) - 1) }
        return Array(record[record.startIndex..<end])
    }

    /// PalmDOC: what's repeated is said by how far back it was.
    static func unpack(_ packed: [UInt8], onto text: inout [UInt8]) {
        let begin = text.count
        var place = 0
        while place < packed.count {
            let byte = packed[place]
            place += 1
            switch byte {
            case 1...8:
                let end = min(place + Int(byte), packed.count)
                text += packed[place..<end]
                place = end
            case 0x80...0xBF:
                guard place < packed.count else { return }
                let pair = Int(byte) << 8 | Int(packed[place])
                place += 1
                let back = (pair & 0x3FFF) >> 3
                guard back > 0, text.count - back >= begin else { continue }
                for _ in 0..<(pair & 7) + 3 { text.append(text[text.count - back]) }
            case 0xC0...:
                text.append(32)
                text.append(byte ^ 0x80)
            default:
                text.append(byte)
            }
        }
    }

    /// The other one: codes of one to 32 bits, each for a phrase that is
    /// packed itself.
    private struct Phrases {
        private var short: [(length: Int, ends: Bool, most: UInt64)] = []
        private var least: [UInt64] = [0]
        private var most: [UInt64] = [0]
        private var phrases: [(bytes: [UInt8], isPlain: Bool)] = []

        init?(_ records: [[UInt8]]) {
            guard let codes = records.first, codes.count > 24, Array(codes[0..<4]) == Array("HUFF".utf8) else { return nil }
            let first = codes.big32(8)
            let second = codes.big32(12)
            guard first + 1_024 <= codes.count, second + 256 <= codes.count else { return nil }
            for index in 0..<256 {
                let value = codes.big32(first + index * 4)
                let length = value & 0x1F
                guard length > 0 else { return nil }
                short.append((length, value & 0x80 != 0, (UInt64(value >> 8) + 1) << UInt64(32 - length) - 1))
            }
            for length in 1...32 {
                least.append(UInt64(codes.big32(second + (length - 1) * 8)) << UInt64(32 - length))
                most.append((UInt64(codes.big32(second + (length - 1) * 8 + 4)) + 1) << UInt64(32 - length) - 1)
            }
            for record in records.dropFirst() {
                guard record.count > 16, Array(record[0..<4]) == Array("CDIC".utf8) else { return nil }
                let bits = record.big32(12)
                guard bits < 32 else { return nil }
                for index in 0..<min(1 << bits, max(0, record.big32(8) - phrases.count)) {
                    guard 18 + index * 2 <= record.count else { return nil }
                    let place = 16 + record.big16(16 + index * 2)
                    guard place + 2 <= record.count else { return nil }
                    let length = record.big16(place)
                    let end = place + 2 + (length & 0x7FFF)
                    guard end <= record.count else { return nil }
                    phrases.append((Array(record[(place + 2)..<end]), length & 0x8000 != 0))
                }
            }
        }

        mutating func unpack(_ packed: [UInt8], onto text: inout [UInt8], depth: Int = 0) {
            guard depth < 32 else { return }
            var left = packed.count * 8
            var place = 0
            // A phrase is a few words; one made of others without end isn't.
            while left > 0, text.count < (depth > 0 ? 65_536 : 200 << 20) {
                // The next 32 bits, with zeros after the end.
                var window: UInt64 = 0
                for index in 0..<5 {
                    let at = place / 8 + index
                    window = window << 8 | UInt64(at < packed.count ? packed[at] : 0)
                }
                let code = window >> UInt64(8 - place % 8) & 0xFFFF_FFFF
                var (length, ends, highest) = short[Int(code >> 24)]
                if !ends {
                    while length < 32, code < least[length] { length += 1 }
                    highest = most[length]
                }
                place += length
                left -= length
                guard left >= 0, highest >= code else { return }
                let index = Int((highest - code) >> UInt64(32 - length))
                guard index < phrases.count else { return }
                if !phrases[index].isPlain {
                    let inside = phrases[index].bytes
                    // One that holds itself ends here.
                    phrases[index] = ([], true)
                    var plain: [UInt8] = []
                    unpack(inside, onto: &plain, depth: depth + 1)
                    phrases[index] = (plain, true)
                }
                text += phrases[index].bytes
            }
        }
    }
}

nonisolated private extension Array where Element == UInt8 {
    /// Numbers with their large end first; 0 past the end.
    func big16(_ place: Int) -> Int { place >= 0 && place + 2 <= count ? Int(self[place]) << 8 | Int(self[place + 1]) : 0 }
    func big32(_ place: Int) -> Int { big16(place) << 16 | big16(place + 2) }
}
