//
//  TokenEstimator.swift
//  LocalMind
//

import Foundation
/// How many tokens a text comes to, without a model's own vocabulary file.
///
/// Every kind of text has a price per word, letter, digit or sign, set by
/// counting some 1,500 texts in 18 languages, code, tables and real answers
/// with the tokenizers of Qwen 3, Gemma 3, Mistral NeMo, DeepSeek V3 and
/// Llama 3.1. It comes within about a tenth of the second highest of the
/// five: a little too many costs an old message, too few overruns the window.
///
/// It used to go by word length alone. English prose was counted a third too
/// high, so chats lost their oldest messages with room to spare, and Greek,
/// Arabic, Turkish and digits too low.
nonisolated enum TokenEstimator {
    /// What the chat's token count says on hover: a note once the chat is
    /// longer than the context window, where the model no longer reads all
    /// of it and the oldest messages go into a summary. nil while it fits.
    static func contextNote(tokens: Int, window: Int, isAdjustable: Bool = true, server: String? = nil,
                            isModelsLimit: Bool = false) -> String? {
        guard window > 0, tokens > window else { return nil }
        let whose = isModelsLimit ? "context this model was made for" : server.map { "context window \($0) loaded the model with" } ?? (isAdjustable ? "context window (Settings → Chat)" : "context window Apple Intelligence has")
        return "This chat is longer than the \(window / 1024)K-token \(whose), so the model reads a summary of its oldest messages instead of the messages themselves."
    }

    static func estimate(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }

        var tokens = 0.0
        // Words in Latin letters are priced twice, as in a language whose
        // everyday words are each one token and as in any other (or code),
        // and the total is settled once it's clear which this is.
        var known = 0.0, other = 0.0
        var words = 0, familiar = 0
        var word = Word()
        func endWord() {
            guard word.length > 0 else { return }
            let length = word.length, beyond = Double(max(0, length - 10))
            switch length {
            case ..<4: known += 1.05; other += 0.8
            case 4..<7: known += 1.1; other += 1.65
            case 7..<10: known += 1.3; other += 2.4
            default: known += 1.6 + 0.2 * beyond; other += 3.4 + 0.25 * beyond
            }
            other += 0.6 * Double(word.accents)
            words += 1
            if word.isVietnamese || (length < 5 && everydayWords.contains(word.start)) { familiar += 1 }
            word = Word()
        }

        var previous = Kind.space
        for scalar in text.unicodeScalars {
            let kind = kind(of: scalar)
            if kind == .latin {
                word.add(scalar)
                previous = .latin
                continue
            }
            endWord()
            switch kind {
            case .latin, .space: break
            // One token, however many there are in a row.
            case .newline: if previous != .newline { tokens += 0.5 }
            case .indent: if previous == .space { tokens += 1 }
            case .letters(let price): tokens += price
            case .sign: tokens += 0.6
            }
            // A second space makes an indent, and a third belongs to it.
            previous = kind == .space && previous == .space ? .indent : kind
        }
        endWord()

        // About a quarter of the words of any English text are these.
        let share = words == 0 ? 0 : min(1, Double(familiar) / Double(words) / 0.2)
        return max(1, Int((tokens + share * known + (1 - share) * other).rounded()))
    }

    private enum Kind: Equatable {
        case latin, space, indent, newline, sign
        /// Priced by the letter, whatever the word.
        case letters(Double)
    }

    /// A word in Latin letters, as it's read.
    private struct Word {
        var length = 0
        var accents = 0
        var isVietnamese = false
        /// The first four letters in lower case, a byte each.
        var start: UInt32 = 0

        mutating func add(_ scalar: Unicode.Scalar) {
            let value = scalar.value
            // An accent written after its letter is part of it.
            if 0x300..<0x370 ~= value {
                if [0x309, 0x31B, 0x323].contains(value) { isVietnamese = true } else { accents += 1 }
                return
            }
            length += 1
            if length < 5 { start = start << 8 | (value < 0x80 ? value | 0x20 : 0) }
            if 0x1EA0..<0x1F00 ~= value || 0x1A0...0x1B0 ~= value {
                isVietnamese = true
            } else if value > 0x7F {
                accents += 1
            }
        }
    }

    private static let everydayWords = Set(
        ["the", "of", "and", "to", "in", "is", "a", "that", "for", "it", "as", "with", "was", "on", "are", "be", "by",
         "this", "from", "or", "an"].map { $0.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
    )

    private static func kind(of scalar: Unicode.Scalar) -> Kind {
        let value = scalar.value
        if value < 0x80 {
            switch value {
            case 0x41...0x5A, 0x61...0x7A: return .latin
            // Llama reads numbers three digits at a time, the others one.
            case 0x30...0x39: return .letters(1.15)
            case 0x20, 0x09: return .space
            case 0x0A, 0x0D: return .newline
            default: return .sign
            }
        }
        switch value {
        case 0xAA, 0xB5, 0xBA, 0xC0..<0xD7, 0xD8..<0xF7, 0xF8..<0x370, 0x1E00..<0x1F00: return .latin
        case 0x370..<0x400, 0x1F00..<0x2000: return .letters(0.53)  // Greek
        case 0x400..<0x590: return .letters(0.34)                   // Cyrillic, Armenian
        case 0x590..<0x900: return .letters(0.44)                   // Hebrew, Arabic, Syriac
        case 0x900..<0xE00: return .letters(0.69)                   // Devanagari to Sinhala
        case 0xE00..<0x1100, 0x1780..<0x1800: return .letters(0.6)  // Thai, Lao, Tibetan, Burmese, Georgian, Khmer
        case 0x3040..<0x3100: return .letters(0.7)                  // Kana
        case 0x1100..<0x1200, 0x3130..<0x3190, 0xAC00..<0xD7B0: return .letters(0.7)  // Hangul
        case 0x3400..<0xA000, 0xF900..<0xFB00, 0x20000..<0x30000: return .letters(0.88)  // Han
        case 0xA0, 0x2000...0x200A, 0x202F, 0x3000: return .space
        case 0x85, 0x2028, 0x2029: return .newline
        // Arrows, bullets and emoji, with the parts one is made of.
        case 0x200D, 0x2190..<0x2C00, 0xFE00..<0xFE10, 0x1F000...: return .letters(1.3)
        default: return .sign
        }
    }
}
