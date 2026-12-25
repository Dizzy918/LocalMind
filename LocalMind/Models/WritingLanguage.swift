import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// What language the cards, slides and the rest are to be written in. Told
/// "the language of the topic", a model wrote cards about the French
/// Revolution in French; it has to be named.
nonisolated enum WritingLanguage {
    /// The line for a prompt. `language` as a model knows it, "English"; nil
    /// when it can't be told.
    static func rule(_ language: String?, of what: String, isAsked: Bool) -> String {
        guard let language else { return "Write in the language of \(what)" }
        return "Write in \(language)" + (isAsked ? ", unless \(what) asks for another language" : "")
    }

    #if canImport(NaturalLanguage)
    /// The language of a text, or of the few words of a topic. `preferred`
    /// are the languages the Mac is used in: "bees" alone could be Dutch.
    static func name(of text: String, preferred: [String] = Locale.preferredLanguages) -> String? {
        let text = String(text.prefix(2_000))
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        guard letters.count > 1 else { return nil }
        func isMostly(_ range: ClosedRange<UInt32>) -> Bool { letters.count(where: { range.contains($0.value) }) * 2 > letters.count }
        let isCyrillic = isMostly(0x400...0x52F), isLatin = isMostly(0...0x24F)

        func guess(among languages: [NLLanguage] = []) -> (NLLanguage, Double)? {
            let recognizer = NLLanguageRecognizer()
            if !languages.isEmpty { recognizer.languageConstraints = languages }
            recognizer.processString(text)
            return recognizer.languageHypotheses(withMaximum: 1).first.map { ($0.key, $0.value) }
        }
        guard let free = guess() else { return nil }
        // A whole text tells for itself.
        if letters.count > 200 || !isLatin && !isCyrillic { return Translating.nameForModel(free.0.rawValue) }
        let own = preferred.map { NLLanguage(Translating.base($0)) }.filter { !otherLetters.contains($0) && cyrillic.contains($0) == isCyrillic }
        // So does a sentence it's sure of, but Bulgarian is soon taken for
        // Russian.
        if letters.count > 15, free.1 >= 0.85, isLatin || own.isEmpty { return Translating.nameForModel(free.0.rawValue) }
        let known = isLatin && !own.contains(.english) ? own + [.english] : own
        guard let first = known.first else { return nil }
        return Translating.nameForModel((known.count == 1 ? first : guess(among: known)?.0 ?? first).rawValue)
    }

    private static let cyrillic: Set<NLLanguage> = [.bulgarian, .russian, .ukrainian, .kazakh, .mongolian, NLLanguage("sr"), NLLanguage("mk"), NLLanguage("be")]
    private static let otherLetters: Set<NLLanguage> = [
        .greek, .hebrew, .arabic, .persian, .urdu, .hindi, .bengali, .marathi, .gujarati, .punjabi, .tamil, .telugu, .kannada, .malayalam,
        .oriya, .sinhalese, .thai, .lao, .khmer, .burmese, .georgian, .armenian, .amharic, .tibetan,
        .japanese, .korean, .simplifiedChinese, .traditionalChinese,
    ]
    #endif
}
