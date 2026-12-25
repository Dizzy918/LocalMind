import Foundation

/// Something ⌘K can go to or do.
nonisolated struct PaletteItem: Identifiable, Equatable {
    /// In the order they're listed when a search finds them equally well.
    enum Kind: Int, CaseIterable {
        case command, chat, project, agent, tool, app, note, book, deck, slides, podcast, mindMap, document, setting

        var label: String {
            switch self {
            case .command: ""
            case .chat: "Chat"
            case .project: "Project"
            case .agent: "Agent"
            case .tool: "Tool"
            case .app: "App"
            case .note: "Note"
            case .book: "Book"
            case .deck: "Flashcards"
            case .slides: "Slides"
            case .podcast: "Podcast"
            case .mindMap: "Mind Map"
            case .document: "Document"
            case .setting: "Settings"
            }
        }
    }

    let id: String
    let kind: Kind
    let title: String
    /// Other words it's found by: "theme" for "Switch to Dark".
    var words = ""
    /// An SF Symbol, or an emoji for what has one.
    var symbol: String?
    var emoji: String?
    var shortcut: String?
}

/// Finds what's typed in ⌘K among everything it can go to.
nonisolated enum PaletteSearch {
    /// The best first. Every word has to be found, in any order; accents and
    /// capitals don't matter. A title that begins with what was typed leads,
    /// then words that begin with it, then the rest.
    static func results(for query: String, in items: [PaletteItem], limit: Int = 40) -> [PaletteItem] {
        let query = folded(query)
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let phrase = words.joined(separator: " ")
        return items.enumerated()
            .compactMap { place, item in
                score(item, words: words, phrase: phrase).map { (score: $0, place: place, item: item) }
            }
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.item.kind != $1.item.kind { return $0.item.kind.rawValue < $1.item.kind.rawValue }
                // As given: the latest chats first.
                return $0.place < $1.place
            }
            .prefix(limit).map(\.item)
    }

    /// What a sum, a conversion, or a question about days or the time comes to,
    /// answered as it's typed: "1240 * 0.2 = 248".
    static func workedOut(_ query: String, now: Date = Date()) -> String? {
        guard query.count <= 200 else { return nil }
        return Arithmetic.figures(for: query, today: now).first ?? WorldClock.results(in: query, now: now).last
    }

    /// The part of it worth copying: 248.
    static func answer(in workedOut: String) -> String {
        guard let sign = workedOut.range(of: #" [=≈] (?=[^=≈]+$)"#, options: .regularExpression) else { return workedOut }
        let answer = String(workedOut[sign.upperBound...])
        // "12, which taken off leaves 68" is two answers.
        return answer.contains(", ") ? workedOut : answer
    }

    static func score(_ item: PaletteItem, words: [String], phrase: String) -> Int? {
        let title = folded(item.title)
        if title == phrase { return 100 }
        if title.hasPrefix(phrase) { return 80 }
        let titleWords = parts(of: title)
        let others = parts(of: folded(item.words))
        var total = 0
        for word in words {
            if titleWords.contains(where: { $0.hasPrefix(word) }) {
                total += 60
            } else if others.contains(where: { $0.hasPrefix(word) }) {
                total += 40
            } else if word.count > 1 || hasWordCharacter(word), title.contains(word) {
                total += 20
            } else {
                return nil
            }
        }
        return total / words.count
    }

    /// Whether the chats' messages are searched too. One or two letters are in
    /// nearly all of them, but "東京" is a whole word.
    static func looksInsideChats(for query: String) -> Bool {
        query.count > 2 || hasWordCharacter(query)
    }

    /// Chinese, Japanese and Korean: a character is a word or a syllable, and
    /// words aren't set apart by spaces, so few of them begin a title's word.
    private static func hasWordCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x11FF, 0x3040...0x30FF, 0xAC00...0xD7AF: true
            default: scalar.properties.isIdeographic
            }
        }
    }

    private static func parts(of text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            // Curly in names, straight from the keyboard.
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }
}
