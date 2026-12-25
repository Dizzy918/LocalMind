//
//  QuestionLanguage.swift
//  LocalMind
//
//  A question in one language about documents in another. The search goes by
//  the words, and Apple's vectors only know English, so a question in
//  Bulgarian about an English report found nothing, and the model said it
//  knew of no such thing.
//

import Foundation
import NaturalLanguage

nonisolated enum QuestionLanguage {
    static let instructions = "You translate questions for a search. Reply with the translation alone."

    /// The language most of `texts`, the beginnings of documents, are in that
    /// aren't in the question's own, and whether some are in that too. nil
    /// when all of them are, or it's too short to tell.
    static func toSearchIn(for question: String, texts: [String]) -> (language: String, isBesides: Bool)? {
        let letters = question.unicodeScalars.count(where: \.properties.isAlphabetic)
        guard letters >= 8, let own = script(of: question) else { return nil }
        let asked = own == .latin ? language(of: question, atLeast: 0.8) : nil
        var counts: [NLLanguage: Int] = [:]
        var isBesides = false
        for text in texts {
            guard let written = script(of: text), let language = language(of: text, atLeast: 0.5) else { continue }
            // A few words of Bulgarian could as well be Russian: the same
            // letters are near enough.
            if written == own, own == .other || asked == nil || asked == language {
                isBesides = true
                continue
            }
            counts[language, default: 0] += 1
        }
        guard let most = counts.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) })?.key else { return nil }
        return (Translating.nameForModel(most.rawValue), isBesides)
    }

    static func prompt(_ question: String, before: String?, into language: String) -> String {
        (before.map { "Asked before:\n\($0)\n\n" } ?? "")
            + "Translate this question into \(language)\(before == nil ? "" : ", so that it can be understood without what was asked before"):\n\(question)"
    }

    static func read(_ reply: String) -> String? {
        let text = reply.strippingThinkBlocks.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\"“”„"))
        return text.isEmpty || text.count > 600 ? nil : text
    }

    private enum Script { case latin, other }

    private static func script(of text: String) -> Script? {
        let letters = text.prefix(1_000).unicodeScalars.filter(\.properties.isAlphabetic)
        guard letters.count > 2 else { return nil }
        return letters.count(where: { $0.value > 0x24F }) * 2 > letters.count ? .other : .latin
    }

    private static func language(of text: String, atLeast sure: Double) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1_000)))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= sure else { return nil }
        return language
    }
}
