//
//  SpokenAnswer.swift
//  LocalMind
//
//  Reads an answer aloud while it's still being written. It used to wait for
//  the last word, which with a local model and a long answer meant a minute
//  of silence in Voice Mode after every question.
//

import Foundation

/// Hands out an answer a few sentences at a time as it grows: only what is
/// complete, so half a sentence, a table or a code block still arriving is
/// never read, and nothing is read twice.
nonisolated struct SpokenAnswer: Sendable {
    /// What was handed out so far, without its spaces and line breaks: those
    /// differ a little between the text coming in and the finished message.
    private var taken: [Unicode.Scalar] = []

    init() {}

    var hasStarted: Bool { !taken.isEmpty }

    /// The Markdown to read next, or nil if there's nothing complete yet.
    /// `text` is the whole answer so far, without its thinking. The first
    /// piece waits until it's `first` bytes long: "OK." alone doesn't say
    /// which language the rest is in, and so which voice is to read it.
    mutating func next(in text: String, isWhole: Bool, first: Int = 0) -> String? {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard let start = position(in: text, isWhole: isWhole) else { return nil }
        let rest = text[start...]
        let end = isWhole ? rest.endIndex : Self.completeEnd(of: rest)
        let piece = rest[..<end]
        let words = piece.unicodeScalars.filter { !$0.properties.isWhitespace }
        guard !words.isEmpty, isWhole || hasStarted || piece.utf8.count >= first else { return nil }
        taken = isWhole ? [] : taken + words
        return String(piece)
    }

    /// Where the part not handed out yet starts. If the text isn't the one
    /// it was, waits for the finished one and goes on from the line where
    /// they part.
    private func position(in text: String, isWhole: Bool) -> String.Index? {
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        var line = index
        for expected in taken {
            while index < scalars.endIndex, scalars[index].properties.isWhitespace {
                let isBreak = scalars[index] == "\n"
                index = scalars.index(after: index)
                if isBreak { line = index }
            }
            guard index < scalars.endIndex, scalars[index] == expected else { return isWhole ? line : nil }
            index = scalars.index(after: index)
        }
        return index
    }

    // MARK: - What is complete

    /// The end of the last part of `text` that more text can't change.
    static func completeEnd(of text: Substring) -> String.Index {
        var safe = text.startIndex
        var start = text.startIndex
        var fence: MarkdownFence?
        var inFormula = false
        var inTable = false
        while start < text.endIndex {
            guard let lineBreak = text[start...].firstIndex(of: "\n") else {
                if fence == nil, !inFormula, !inTable, let end = lastSentenceEnd(in: text[start...]) { safe = end }
                break
            }
            let line = String(text[start..<lineBreak])
            start = text.index(after: lineBreak)
            if let open = fence {
                guard open.closingCode(in: line) != nil else { continue }
                fence = nil
                safe = start
                continue
            }
            if !inFormula, let opened = MarkdownFence.opened(by: line) {
                fence = opened
                continue
            }
            if !(line.components(separatedBy: "$$").count - 1).isMultiple(of: 2) { inFormula.toggle() }
            if let opening = line.range(of: "\\[", options: .backwards), !line[opening.upperBound...].contains("\\]") {
                // "\\[2pt]" is a formula's line spacing, found only inside one.
                if !inFormula { inFormula = true }
            } else if inFormula, line.contains("\\]") {
                inFormula = false
            }
            // A row alone is no table, and one is read a row at a time with
            // its header known: it waits for the line after its last.
            inTable = line.contains("|")
            guard !inFormula, !inTable, !isToolMarker(line) else { continue }
            safe = start
        }
        return safe
    }

    /// "_🔧 search_", shown while a tool runs and gone from the answer.
    private static func isToolMarker(_ line: String) -> Bool { line.hasPrefix("_🔧 ") }

    /// The end of the last whole sentence in a line still being written. A
    /// sentence is over once the next one has started: "e.g. this" and "3.5"
    /// go on.
    private static func lastSentenceEnd(in line: Substring) -> String.Index? {
        let opening = line.drop(while: \.isWhitespace)
        guard !line.contains("|"), !opening.hasPrefix("```"), !opening.hasPrefix("~~~"),
              !isToolMarker(String(line)) else { return nil }
        var found: String.Index?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let mark = index
            index = line.index(after: index)
            guard ".!?…。！？".contains(character) else { continue }
            while index < line.endIndex, ".!?…。！？\"'”’»)]*_」』）".contains(line[index]) { index = line.index(after: index) }
            guard index < line.endIndex else { break }
            if !"。！？".contains(character) {
                let next = line[index...].drop(while: \.isWhitespace)
                guard line[index].isWhitespace, let first = next.first, !first.isLowercase,
                      !(character == "." && isAbbreviation(line[..<mark], before: first)) else { continue }
            }
            if isBalanced(line[..<index]) { found = index }
        }
        return found
    }

    private static let abbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "prof", "st", "vs", "bzw",
    ]
    /// These only before a number: "No. 5", but "I said no. She left."
    private static let numbered: Set<String> = ["no", "nr", "fig", "eq", "ch", "vol", "approx", "ca"]

    /// Whether the full stop after `text` is part of its last word: "Dr.",
    /// an initial, or the number of a list's item.
    private static func isAbbreviation(_ text: Substring, before next: Character) -> Bool {
        let word = text.reversed().prefix(while: { $0.isLetter || $0.isNumber || $0 == "." }).reversed()
        let before = text.dropLast(word.count)
        if word.allSatisfy(\.isNumber) { return before.allSatisfy(\.isWhitespace) }
        return word.count == 1 && word.first?.isUppercase == true || word.contains(".") && word.allSatisfy { !$0.isNumber }
            || abbreviations.contains(String(word).lowercased())
            || next.isNumber && numbered.contains(String(word).lowercased())
    }

    /// Whether nothing opened in `text` is still open: `code`, **bold**, a
    /// [link](…) or a formula cut in two would be read with its marks.
    private static func isBalanced(_ text: Substring) -> Bool {
        var counts: [Character: Int] = [:]
        for character in text where "`*[]()$".contains(character) { counts[character, default: 0] += 1 }
        // The "*" of a list's item isn't emphasis.
        if text.drop(while: \.isWhitespace).hasPrefix("* ") { counts["*", default: 0] -= 1 }
        guard (text.components(separatedBy: "**").count - 1).isMultiple(of: 2) else { return false }
        return ["`", "*", "$"].allSatisfy { counts[$0, default: 0].isMultiple(of: 2) }
            && counts["["] == counts["]"] && counts["(", default: 0] <= counts[")", default: 0]
    }
}
