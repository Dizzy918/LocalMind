//
//  DocumentWords.swift
//  LocalMind
//
//  Finds documents by the words in them, for the list's search field. It
//  looked at names only, and a file is often remembered by what it says.
//

import Foundation

nonisolated enum DocumentWords {
    struct Found: Equatable, Sendable {
        /// The words where they are, on one line.
        let snippet: String
        /// The words as they're written there.
        let term: String
    }

    /// The documents with a passage that has every word of `search`, and
    /// the first such passage of each.
    static func find(_ search: String, in chunks: [KnowledgeChunk]) -> [UUID: Found] {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        // A letter or two are in every document. One character can be a
        // whole word in Chinese.
        guard let longest = terms.max(by: { $0.count < $1.count }),
              longest.count > 2 || longest.unicodeScalars.contains(where: { $0.value > 0x2E7F }) else { return [:] }
        var found: [UUID: Found] = [:]
        for chunk in chunks where found[chunk.documentID] == nil {
            guard !Task.isCancelled else { return [:] }
            guard terms.allSatisfy({ range(of: $0, in: chunk.text) != nil }) else { continue }
            let phrase = terms.joined(separator: " ")
            guard let match = range(of: phrase, in: chunk.text) ?? range(of: longest, in: chunk.text) else { continue }
            found[chunk.documentID] = Found(
                snippet: snippet(around: match, in: chunk.text), term: String(chunk.text[match])
            )
        }
        return found
    }

    private static func range(of term: String, in text: String) -> Range<String.Index>? {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
    }

    private static func snippet(around range: Range<String.Index>, in text: String) -> String {
        let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        let line = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + line + (end < text.endIndex ? "…" : "")
    }
}
