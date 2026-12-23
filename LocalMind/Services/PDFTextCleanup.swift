//
//  PDFTextCleanup.swift
//  LocalMind
//
//  A PDF holds what's drawn on the page, not words: "configuration" can come
//  out as "conﬁguration", with one character for the joined "fi", or as
//  "configu-" on one line and "ration" on the next. Neither was found by a
//  search for the word, in the knowledge base or in an attached file.
//

import Foundation

nonisolated enum PDFTextCleanup {
    static func clean(_ text: String) -> String {
        joiningBrokenWords(in: spellingOutLigatures(in: text))
    }

    /// The letters drawn as one, for the characters that stand for them.
    private static let ligatures: [Unicode.Scalar: String] = [
        "\u{FB00}": "ff", "\u{FB01}": "fi", "\u{FB02}": "fl", "\u{FB03}": "ffi",
        "\u{FB04}": "ffl", "\u{FB05}": "st", "\u{FB06}": "st"
    ]

    static func spellingOutLigatures(in text: String) -> String {
        guard text.unicodeScalars.contains(where: { ligatures[$0] != nil }) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if let letters = ligatures[scalar] {
                result.append(contentsOf: letters.unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Two letters or more, a hyphen ending the line, and a next line that
    /// goes on in lower case. Not the last part of "state-of-the-" + "art",
    /// and not a hyphen left hanging ("Ein-" + "und Ausgabe").
    private static let brokenWord = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}\x{2010}\-])(\p{L}{2,})[\x{2010}\-][ \t]*\n\x{0C}?[ \t]*(?!(?:und|oder|bzw|bis|and|or|to|et|ou|och|en|of)\b)(\p{Ll}\p{L}+)"#
    )

    /// Puts words split over two lines back together. Whether the hyphen
    /// belongs to the word ("well-known") is judged by the rest of the text.
    static func joiningBrokenWords(in original: String) -> String {
        var text = original
        if text.contains("\u{AD}") {
            // A soft hyphen only ever marks where a word may be broken.
            text = text.replacingOccurrences(of: #"\x{AD}[ \t]*\n?[ \t]*(?=\p{L})"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "\u{AD}", with: "")
        }
        guard let brokenWord else { return text }
        let source = text as NSString
        let matches = brokenWord.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }

        var result = ""
        var rest = ""
        var position = 0
        for match in matches {
            rest += source.substring(with: NSRange(location: position, length: match.range.location - position)) + " "
            position = NSMaxRange(match.range)
        }
        rest += source.substring(from: position)
        let known = words(in: rest)

        position = 0
        for match in matches {
            result += source.substring(with: NSRange(location: position, length: match.range.location - position))
            let start = source.substring(with: match.range(at: 1))
            let end = source.substring(with: match.range(at: 2))
            result += start + (keepsHyphen(start.lowercased(), end.lowercased(), known: known) ? "-" : "") + end
            // Broken over two pages: the next one starts after the word.
            if source.substring(with: match.range).contains(DocumentPages.mark) { result += DocumentPages.mark }
            position = NSMaxRange(match.range)
        }
        return result + source.substring(from: position)
    }

    private static func keepsHyphen(_ start: String, _ end: String, known: Set<String>) -> Bool {
        if known.contains(start + end) { return false }
        if known.contains("\(start)-\(end)") { return true }
        // Both halves are words of their own here: a compound, most likely.
        return known.contains(start) && known.contains(end)
    }

    /// The words of `text` in lower case, compounds whole and in parts.
    private static func words(in text: String) -> Set<String> {
        var found: Set<String> = []
        for piece in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "-" }) {
            found.insert(String(piece))
            guard piece.contains("-") else { continue }
            for part in piece.split(separator: "-") { found.insert(String(part)) }
        }
        return found
    }
}
