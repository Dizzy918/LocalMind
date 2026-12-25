//
//  BookFind.swift
//  LocalMind
//
//  Every place a word is at in a book, with a little of the line around it.
//

import Foundation

nonisolated enum BookFind {
    struct Match: Equatable, Identifiable, Sendable {
        let range: NSRange
        /// The chapter it's in, by its place among them.
        let chapter: Int
        let before: String
        let words: String
        let after: String
        var id: Int { range.location }
    }

    /// "the" is in a novel ten thousand times, which is no use to anyone.
    static let most = 500

    static func matches(of typed: String, in text: String, chapterStarts: [Int]) -> [Match] {
        let term = plain(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !term.isEmpty else { return [] }
        let book = text as NSString
        let page = plain(text) as NSString
        // An accent that's typed is meant.
        let options: NSString.CompareOptions = term.utf8.allSatisfy { $0 < 0x80 } ? [.caseInsensitive, .diacriticInsensitive] : .caseInsensitive
        var found: [Match] = []
        var rest = NSRange(location: 0, length: page.length)
        var chapter = 0
        while found.count < most, rest.length > 0, !Task.isCancelled {
            let range = page.range(of: term, options: options, range: rest)
            guard range.location != NSNotFound, range.length > 0 else { break }
            while chapter + 1 < chapterStarts.count, chapterStarts[chapter + 1] <= range.location { chapter += 1 }
            found.append(match(at: range, in: book, chapter: chapter))
            rest = NSRange(location: NSMaxRange(range), length: page.length - NSMaxRange(range))
        }
        return found
    }

    /// The match to show first: the next one from where the reader is.
    static func first(in matches: [Match], from place: Int) -> Int? {
        matches.isEmpty ? nil : matches.firstIndex { $0.range.location >= place } ?? 0
    }

    /// Books have “don’t” where the keyboard types "don't". Each letter stays
    /// one letter, so that places in it are places in the book.
    private static func plain(_ text: String) -> String {
        var units = Array(text.utf16)
        for index in units.indices {
            switch units[index] {
            case 0x2018, 0x2019: units[index] = 0x27
            case 0x201C, 0x201D, 0x201E: units[index] = 0x22
            case 0xA0, 0x0A: units[index] = 0x20
            default: break
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func match(at range: NSRange, in book: NSString, chapter: Int) -> Match {
        // Its own paragraph only.
        let line = book.paragraphRange(for: range)
        var start = max(line.location, range.location - 36)
        if start > line.location {
            // From a whole word, if one begins there.
            let space = book.range(of: " ", range: NSRange(location: start, length: range.location - start))
            start = space.location == NSNotFound ? book.rangeOfComposedCharacterSequence(at: start).location : NSMaxRange(space)
        }
        var end = min(NSMaxRange(line), NSMaxRange(range) + 90)
        if end < book.length { end = max(NSMaxRange(range), book.rangeOfComposedCharacterSequence(at: end).location) }
        func words(_ from: Int, _ to: Int) -> String {
            book.substring(with: NSRange(location: from, length: max(0, to - from))).replacingOccurrences(of: "\n", with: " ")
        }
        return Match(
            range: range, chapter: chapter,
            before: (start > line.location ? "…" : "") + words(start, range.location),
            words: words(range.location, NSMaxRange(range)), after: words(NSMaxRange(range), end)
        )
    }
}
