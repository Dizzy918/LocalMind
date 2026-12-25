//
//  PlainSearch.swift
//  LocalMind
//
//  Finds a word typed without accents in text that has them: "cafe" in
//  "café", "Zurich" in "Zürich". It reads the text's bytes, since Foundation's
//  own accent-blind search takes many times longer than a plain one, and the
//  sidebar searches every message on every keystroke.
//

import Foundation

nonisolated enum PlainSearch {
    /// Whether `text` holds `term`, whatever the case, and with accents or
    /// without. nil when `term` isn't plain ASCII (one typed with its accents
    /// is meant as it is) or the text's bytes can't be read in place.
    static func contains(_ term: String, in text: String) -> Bool? {
        let needle = term.utf8.map(lowercased)
        guard !needle.isEmpty, needle.allSatisfy({ $0 < 0x80 }) else { return nil }
        return text.utf8.withContiguousStorageIfAvailable { bytes in
            needle.withUnsafeBufferPointer { needle in
                letters.withUnsafeBufferPointer { contains(needle, in: bytes, letters: $0) }
            }
        }
    }

    /// Where `term` is in `text`, as typed if it's there that way, and
    /// otherwise with accents.
    static func range(of term: String, in text: String) -> Range<String.Index>? {
        if let exact = text.range(of: term, options: .caseInsensitive, range: nil, locale: .current) { return exact }
        guard contains(term, in: text) == true else { return nil }
        return text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
    }

    /// The accented Latin letters, U+00C0 to U+024F, as the plain lowercase
    /// letters they're written with, and 0 for the ones that aren't.
    private static let letters: [UInt8] = (0xC0...0x24F).map { (code: UInt32) in
        guard let scalar = Unicode.Scalar(code) else { return 0 }
        let plain = String(Character(scalar)).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8
        guard plain.count == 1, let letter = plain.first, letter < 0x80 else { return 0 }
        return letter
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte
    }

    private static func contains(
        _ needle: UnsafeBufferPointer<UInt8>, in text: UnsafeBufferPointer<UInt8>, letters: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        /// The letter at `place` without its accent, and how many bytes it takes.
        func letter(at place: Int) -> (plain: UInt8, length: Int) {
            let byte = text[place]
            if byte < 0x80 { return (lowercased(byte), 1) }
            guard byte >= 0xC3, byte <= 0xC9, place + 1 < text.count else { return (0, 1) }
            let code = Int(byte & 0x1F) << 6 | Int(text[place + 1] & 0x3F)
            return (letters[code - 0xC0], 2)
        }

        var start = 0
        while start < text.count {
            let first = letter(at: start)
            if first.plain == needle[0], first.plain != 0 {
                var place = start + first.length
                var matched = 1
                while matched < needle.count, place < text.count {
                    // An accent on its own, after its letter: U+0300 to U+036F.
                    if text[place] == 0xCC || (text[place] == 0xCD && place + 1 < text.count && text[place + 1] < 0xB0) {
                        place += 2
                        continue
                    }
                    let next = letter(at: place)
                    guard next.plain == needle[matched] else { break }
                    matched += 1
                    place += next.length
                }
                if matched == needle.count { return true }
            }
            start += first.length
        }
        return false
    }
}
