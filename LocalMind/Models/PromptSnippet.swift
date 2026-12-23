//
//  PromptSnippet.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import Foundation

/// A saved prompt the user can insert into the input with one click —
/// the "prompt library" behind the book button in the chat input bar.
nonisolated struct PromptSnippet: Identifiable, Codable, Sendable, Hashable {
    let id: UUID
    var title: String
    var text: String
    let createdAt: Date

    init(id: UUID = UUID(), title: String, text: String, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.text = text
        self.createdAt = createdAt
    }

    /// The saved prompts a "/" at the start of the message box offers: those
    /// with a word in their name starting with each word typed after it,
    /// ignoring case and accents, in the library's order — "/sum" finds
    /// "Summarize" but not "Résumé". "/" alone offers them all. None once the
    /// text is more than a "/" and a name: a line break, or a second "/" as
    /// in a path, ends the offer.
    static func matching(slashCommand input: String, in snippets: [PromptSnippet], limit: Int = 6) -> [PromptSnippet] {
        guard input.hasPrefix("/"), !input.contains("\n") else { return [] }
        let query = input.dropFirst()
        guard !query.contains("/") else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = snippets.filter { snippet in
            let nameWords = snippet.title.split { !$0.isLetter && !$0.isNumber }
            return words.allSatisfy { word in
                nameWords.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
            }
        }
        return Array(matches.prefix(limit))
    }

    /// The name to save a prompt under: the one typed, or the start of its
    /// first line.
    static func title(_ typed: String, for text: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.isEmpty else { return typed }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)[0]
        return line.count > 30 ? "\(line.prefix(30))…" : line
    }

    /// Fills template variables into snippet text on insert:
    /// `{{date}}` → "Jul 19, 2026", `{{time}}` → "9:41 AM",
    /// `{{clipboard}}` → current pasteboard text (empty when unavailable).
    /// Matching is case-insensitive. Date and clipboard are parameters so
    /// the expansion is a pure, testable function.
    static func expandVariables(in text: String, date: Date = Date(), clipboard: String? = nil) -> String {
        guard text.contains("{{") else { return text }
        let replacements: [(pattern: String, value: String)] = [
            ("{{date}}", date.formatted(date: .abbreviated, time: .omitted)),
            ("{{time}}", date.formatted(date: .omitted, time: .shortened)),
            ("{{clipboard}}", clipboard ?? "")
        ]
        var result = text
        for (pattern, value) in replacements {
            // Copy across rather than replacing in place: a value that itself
            // contains the placeholder (copied text reading "{{clipboard}}")
            // would otherwise be matched again forever.
            var output = ""
            var rest = result[...]
            while let range = rest.range(of: pattern, options: .caseInsensitive) {
                output += rest[..<range.lowerBound]
                output += value
                rest = rest[range.upperBound...]
            }
            output += rest
            result = output
        }
        return result
    }
}
