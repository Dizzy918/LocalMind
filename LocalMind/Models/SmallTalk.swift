//
//  SmallTalk.swift
//  LocalMind
//
//  "Hi" and "Thanks!" ask for nothing. With documents switched on, they were
//  looked up all the same: the model read four passages before it could say
//  "You're welcome", and named them as its sources.
//

import Foundation

nonisolated enum SmallTalk {
    /// Whether `message` is only a greeting, a thank-you or an "OK". With any
    /// other word or a question mark in it, it isn't: "OK, and why?" may be
    /// about the documents.
    static func isAll(of message: String) -> Bool {
        guard message.count <= 60, !message.contains(where: { "?？؟".contains($0) }) else { return false }
        let words = message
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
        return words.contains(where: courtesies.contains)
            && words.allSatisfy { courtesies.contains($0) || fillers.contains($0) }
    }

    /// In English, Bulgarian and some of the languages beside them, as the
    /// document search knows its everyday words.
    private static let courtesies = folded([
        "hi", "hello", "hey", "hiya", "morning", "afternoon", "evening", "goodbye", "bye", "thanks", "thank", "thx", "ty",
        "cheers", "welcome", "ok", "okay", "cool", "great", "perfect", "nice", "awesome", "excellent", "wonderful", "lovely",
        "здравей", "здравейте", "здрасти", "привет", "благодаря", "мерси", "супер", "чудесно", "страхотно", "отлично", "добре",
        "довиждане", "чао", "спасибо", "хорошо", "пока",
        "hallo", "danke", "dankeschön", "tschüss", "super", "toll", "prima", "bonjour", "salut", "merci", "bonsoir", "parfait",
        "hola", "gracias", "adiós", "perfecto", "ciao", "grazie", "perfetto", "buongiorno", "olá", "obrigado", "obrigada"
    ])
    private static let fillers = folded([
        "you", "very", "much", "so", "a", "lot", "that's", "thats", "that", "it", "it's", "is", "all", "for", "now", "good",
        "there", "again", "and", "many", "the", "help", "your", "really", "localmind", "all's", "well", "done",
        "ти", "ви", "много", "добро", "утро", "ден", "вечер", "добър", "добра", "това", "е", "всичко", "за", "помощта", "сега", "и",
        "большое", "очень", "vielen", "dank", "guten", "tag", "morgen", "abend", "sehr", "gut",
        "beaucoup", "muchas", "mille", "buenos", "días", "muito", "bien", "très"
    ])

    private static func folded(_ words: [String]) -> Set<String> {
        Set(words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) })
    }
}
