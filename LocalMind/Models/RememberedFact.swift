//
//  RememberedFact.swift
//  LocalMind
//
//  "Remember that I'm vegetarian." The model said it would, and the next chat
//  knew nothing of it: only Personal Context goes along everywhere, and that
//  was a text box in Settings.
//

import Foundation
import NaturalLanguage

nonisolated enum RememberedFact {
    /// A page of text belongs in the documents, not in every prompt.
    static let maximumLength = 300

    /// What `message` asks to have remembered; nil when it doesn't. Only its
    /// first sentence, as a question often follows ("… What's for dinner?"),
    /// or up to one after a colon, where a list of things is given.
    static func asked(in message: String) -> String? {
        var text = message.prefix(1_000).replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for polite in ["hey,", "hi,", "please", "can you", "could you", "please", "моля,", "моля", "bitte", "пожалуйста,", "пожалуйста", "por favor,", "por favor", "s'il te plaît,", "per favore,"] { strip(polite + " ", from: &text) }
        guard let lead = leads.first(where: { strip($0, from: &text) }) else {
            // "Remember my name is Ana": all but the verb is the fact.
            guard openings.contains(where: { text.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }),
                  strip("remember ", from: &text) else { return nil }
            return fact(from: sentences(of: text).prefix(1))
        }
        let all = sentences(of: text)
        return fact(from: lead.hasSuffix(":") ? all.prefix { !isQuestion($0) } : all.prefix(1))
    }

    /// A whole message as a fact, for one picked by hand; nil when it's too
    /// long or has files in it.
    static func whole(_ message: String) -> String? {
        let parts = ComposerAttachment.split(message)
        guard parts.attachments.isEmpty else { return nil }
        return fact(from: [parts.text])
    }

    private static func fact(from sentences: some Collection<String>) -> String? {
        guard !sentences.contains(where: isQuestion) else { return nil }
        // One line each, so it can be found and taken out again.
        let text = sentences.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let first = text.first, text.count > 2, text.count <= maximumLength else { return nil }
        return first.uppercased() + text.dropFirst()
    }

    private static func isQuestion(_ sentence: String) -> Bool {
        sentence.trimmingCharacters(in: .whitespacesAndNewlines).last.map { "?？؟".contains($0) } ?? false
    }

    private static func sentences(of text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }
    }

    @discardableResult
    private static func strip(_ lead: String, from text: inout String) -> Bool {
        guard let range = text.range(of: lead, options: [.anchored, .caseInsensitive]) else { return false }
        text = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }

    /// Not "remember to" or "remember when", which are about something else.
    private static let leads = [
        "remember that ", "remember this:", "remember:", "always remember that ", "don't forget that ", "keep in mind that ",
        "запомни, че ", "запомни че ", "запомни:", "помни, че ",
        "merk dir, dass ", "merk dir:", "recuerda que ", "recuerda:", "souviens-toi que ", "retiens que ", "ricorda che ", "ricordati che ",
        "не забравяй, че ", "не забравяй че ", "помни че ", "имай предвид, че ", "имай предвид че ",
        "запомни, что ", "запомни что ", "помни, что ", "не забудь, что ", "учти, что ", "запам'ятай, що ", "пам'ятай, що ",
        "merke dir, dass ", "merk dir dass ", "denk daran, dass ", "vergiss nicht, dass ", "no olvides que ", "ten en cuenta que ",
        "n'oublie pas que ", "rappelle-toi que ", "retiens bien que ", "non dimenticare che ", "tieni presente che ",
        "lembre-se de que ", "lembre-se que ", "lembra-te que ", "lembra-te de que ", "não se esqueça de que ", "não te esqueças que ",
        "onthoud dat ", "vergeet niet dat ", "pamiętaj, że ", "zapamiętaj, że ", "nie zapomnij, że ", "pamatuj si, že ", "zapamatuj si, že ",
        "zapamti da ", "запамти да ", "ține minte că ", "nu uita că ", "kom ihåg att ", "glöm inte att ", "husk at ", "husk, at ", "glem ikke at ",
        "muista että ", "muista, että ", "θυμήσου ότι ", "jegyezd meg, hogy ", "ne feledd, hogy "
    ]
    private static let openings = ["remember i ", "remember i'm ", "remember i've ", "remember my ", "remember we "]

    // MARK: - In Personal Context

    static func isIn(_ context: String, _ fact: String) -> Bool {
        lines(of: context).contains { isSame($0, fact) }
    }

    static func adding(_ fact: String, to context: String) -> String {
        guard !isIn(context, fact) else { return context }
        let kept = context.trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? fact : kept + "\n" + fact
    }

    static func removing(_ fact: String, from context: String) -> String {
        lines(of: context).filter { !isSame($0, fact) }.joined(separator: "\n")
    }

    private static func lines(of context: String) -> [String] { context.components(separatedBy: "\n") }

    private static func isSame(_ line: String, _ fact: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(fact) == .orderedSame
    }
}
