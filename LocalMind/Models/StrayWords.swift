//
//  StrayWords.swift
//  LocalMind
//
//  Words of another language in what a model wrote in Bulgarian, Greek or any
//  other with letters of its own. Models slip now and then: a "Printed" in
//  the middle of a podcast, or the notes under a slide spelled out in Latin
//  letters, and then a voice reads it aloud.
//

import Foundation
import NaturalLanguage

nonisolated enum StrayWords {
    static let instructions = "You correct lines of a text that has slipped into another language or alphabet. Reply with the corrected lines alone, each with its number."

    /// What a chat in Bulgarian, Greek and the like is answered at. With the
    /// usual 0.7, words of other languages got into two answers out of three
    /// from a good model, and into one of five with this.
    static let steadyTemperature = 0.3

    /// Whether `text` is written mostly in letters other than Latin ones.
    static func isInOtherLetters(_ text: String) -> Bool {
        let letters = text.prefix(2_000).unicodeScalars.filter(\.properties.isAlphabetic)
        return letters.count > 1 && letters.count(where: isLatin) * 2 < letters.count
    }

    /// The numbers of the lines to put right; none in a text in Latin letters,
    /// where a foreign word can't be told by its letters.
    static func lines(in reply: String, source: String) -> [Int] {
        let letters = reply.unicodeScalars.filter(\.properties.isAlphabetic)
        guard letters.count > 40, letters.count(where: isLatin) * 5 < letters.count * 2, !letters.contains(where: isKana) else { return [] }
        let hasIdeographs = source.unicodeScalars.contains(where: isIdeograph)
            || letters.count(where: isIdeograph) * 5 > letters.count
        let known = Set(words(of: source))
        let lines = reply.components(separatedBy: "\n")
        let found = lines.indices.filter { index in
            let line = content(of: lines[index])
            if !hasIdeographs, line.unicodeScalars.contains(where: isIdeograph) { return true }
            return words(of: line).contains { word in
                let latin = word.unicodeScalars.count(where: isLatin)
                guard latin > 0, !known.contains(word) else { return false }
                // "неAlways" too, but not "DVD" or "5G".
                return latin > 2 && !isShort(word, in: line)
            }
        }
        // A subject that's full of such words, like programming.
        return found.count * 2 > lines.count(where: { !$0.isEmpty }) ? [] : Array(found)
    }

    /// Whether a word is partly in Latin letters and partly in others. Not
    /// one with a mark between them, like "DVD-та".
    static func mixesLetters(_ text: String) -> Bool {
        words(of: text).contains { word in
            let letters = word.unicodeScalars.filter(\.properties.isAlphabetic)
            let latin = letters.count(where: isLatin)
            return latin > 0 && latin < letters.count && !letters.contains(where: { isIdeograph($0) || isKana($0) })
        }
    }

    static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4_000)))
        return recognizer.dominantLanguage.map { Translating.nameForModel($0.rawValue) }
    }

    static func prompt(_ numbers: [Int], of reply: String, language: String) -> String {
        let lines = reply.components(separatedBy: "\n")
        return """
        These lines are from a text in \(language):
        \(numbers.map { "\($0 + 1)| \(content(of: lines[$0]))" }.joined(separator: "\n"))

        Some words in them are in another language, or \(language) spelled in the wrong letters. Write every line again wholly in \(language), in its own alphabet, with the same meaning. Leave names of products and terms that are always written in Latin letters. Keep the number and the | before each line.
        """
    }

    /// `reply` with the lines `answer` gives anew; one that isn't better stays.
    static func corrected(_ reply: String, _ numbers: [Int], with answer: String) -> String {
        var lines = reply.components(separatedBy: "\n")
        for line in answer.strippingThinkBlocks.components(separatedBy: .newlines) {
            guard let bar = line.firstIndex(of: "|"), let number = Int(line[..<bar].filter(\.isNumber)), numbers.contains(number - 1) else { continue }
            let new = line[line.index(after: bar)...].trimmingCharacters(in: .whitespaces), old = content(of: lines[number - 1])
            guard new.count * 3 > old.count, new.count < old.count * 3, foreign(new) < foreign(old) else { continue }
            lines[number - 1] = lines[number - 1].dropLast(old.count) + new
        }
        return lines.joined(separator: "\n")
    }

    /// Without the format's own "Notes:", "A:" or "- " before it.
    static func content(of line: String) -> String {
        guard let match = line.firstMatch(of: /^\s*(?:#{1,6}\s+|[-*•]\s+|(?:Notes|[ABQ]):\s*)+/) else { return line }
        return String(line[match.range.upperBound...])
    }

    private static func foreign(_ text: String) -> Int {
        text.unicodeScalars.count { isLatin($0) || isIdeograph($0) }
    }

    private static func words(of text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "НАТО (NATO)", "XIX", "DNA": written so in every language.
    private static func isShort(_ word: String, in line: String) -> Bool {
        word.count <= 6 && line.contains(word.uppercased())
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic && (scalar.value < 0x250 || (0x1E00...0x1EFF).contains(scalar.value))
    }
    private static func isIdeograph(_ scalar: Unicode.Scalar) -> Bool { (0x4E00...0x9FFF).contains(scalar.value) }
    private static func isKana(_ scalar: Unicode.Scalar) -> Bool { (0x3040...0x30FF).contains(scalar.value) }
}

extension AIServiceManager {
    /// `reply` with the lines that slipped into another language put right.
    /// As it was when the model can't be asked.
    func withoutStrayWords(_ reply: String, source: String) async -> String {
        let written = reply.strippingThinkBlocks
        let numbers = StrayWords.lines(in: written, source: source)
        guard !numbers.isEmpty, let service = currentService, let language = StrayWords.language(of: written) else { return reply }
        var parameters = parameters(temperature: 0.2)
        parameters.thinksFirst = false
        beginRequest()
        defer { endRequest() }
        guard let answer = try? await service.generateOnce(
            prompt: StrayWords.prompt(numbers, of: written, language: language), systemPrompt: StrayWords.instructions,
            modelOverride: nil, parameters: parameters, tools: nil
        ) else { return reply }
        return StrayWords.corrected(written, numbers, with: answer)
    }
}
