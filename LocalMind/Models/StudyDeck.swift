import Foundation

/// A question to be asked again until it's known, less and less often.
nonisolated struct StudyCard: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var front: String
    var back: String
    /// How many times in a row it was known.
    var step = 0
    /// When it's next asked. A new card is due at once.
    var due = Date.distantPast

    /// Without a question or an answer yet, there's nothing to ask.
    var isBlank: Bool {
        front.allSatisfy(\.isWhitespace) || back.allSatisfy(\.isWhitespace)
    }

    enum Reply: CaseIterable { case again, good, easy }

    /// Days until it's asked again, by how often it was known.
    static let days: [Double] = [0, 1, 3, 7, 16, 35, 90, 180]

    /// The step after `reply`; an easy one skips one.
    func step(after reply: Reply) -> Int {
        switch reply {
        case .again: 0
        case .good: min(step + 1, Self.days.count - 1)
        case .easy: min(step + 2, Self.days.count - 1)
        }
    }

    /// Whether it's looked at before its time. Knowing it then says little:
    /// gone through five times in a day, a card was put off for half a year.
    func isEarly(_ now: Date = Date()) -> Bool { step > 0 && due > now }

    mutating func answer(_ reply: Reply, now: Date = Date()) {
        if reply != .again, isEarly(now) { return }
        step = step(after: reply)
        // One not known comes back in the same sitting.
        due = step == 0 ? now.addingTimeInterval(60) : now.addingTimeInterval(Self.days[step] * 86_400)
    }

    /// "tomorrow", for the button that sets it.
    func wait(after reply: Reply, now: Date = Date()) -> String {
        let days = reply != .again && isEarly(now)
            ? max(1, Int((due.timeIntervalSince(now) / 86_400).rounded())) : Int(Self.days[step(after: reply)])
        switch days {
        case 0: return "soon"
        case 1: return "tomorrow"
        case ..<14: return "in \(days) days"
        case ..<60: return "in \(Int((Double(days) / 7).rounded())) weeks"
        default: return "in \(days / 30) months"
        }
    }
}

nonisolated struct StudyDeck: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var cards: [StudyCard]
    var profileID: UUID?
    var createdAt = Date()
    /// What it was made from, for more cards later.
    var source: String?
    /// The answer is shown and the question asked for: with words of a
    /// language, that's the harder way round.
    var isReversed: Bool?
    /// Answers are typed before they're shown.
    var isTyped: Bool?

    /// What a card shows, and what's to be known.
    func sides(of card: StudyCard) -> (asked: String, answer: String) {
        isReversed == true ? (card.back, card.front) : (card.front, card.back)
    }

    /// Whether what was typed is the answer, but for capitals, marks and
    /// what's in brackets.
    static func isRight(_ typed: String, for answer: String) -> Bool {
        func key(_ text: String) -> String {
            text.precomposedStringWithCompatibilityMapping.lowercased()
                .split { !$0.isLetter && !$0.isNumber && !$0.isSymbol }.joined(separator: " ")
        }
        var bare = answer
        while let open = bare.firstIndex(of: "("), let end = bare[open...].firstIndex(of: ")") { bare.removeSubrange(open...end) }
        let typed = key(typed)
        return !typed.isEmpty && (typed == key(answer) || typed == key(bare))
    }

    /// `found` without those that ask what a card here asks.
    func new(_ found: [StudyCard]) -> [StudyCard] {
        func key(_ card: StudyCard) -> String { card.front.lowercased().filter { $0.isLetter || $0.isNumber } }
        let known = Set(cards.map(key))
        return found.filter { !known.contains(key($0)) }
    }

    /// For Anki's File → Import, and any other program that takes columns.
    var ankiText: String {
        func field(_ text: String) -> String {
            guard text.contains(where: { "\t\"".contains($0) || $0.isNewline }) else { return text }
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return "#separator:tab\n#html:false\n"
            + cards.filter { !$0.isBlank }.map { "\(field($0.front))\t\(field($0.back))\n" }.joined()
    }

    /// When the next card is asked.
    var nextDue: Date? { cards.filter { !$0.isBlank }.map(\.due).min() }

    func due(at now: Date = Date()) -> [StudyCard] {
        cards.filter { $0.due <= now && !$0.isBlank }.sorted { $0.due < $1.due }
    }

    /// Cards known at least three times in a row.
    var knownCount: Int { cards.count { $0.step >= 3 } }
}

/// One question of a quiz, with answers to choose from.
nonisolated struct QuizQuestion: Equatable, Sendable {
    let card: StudyCard
    let choices: [String]

    /// Every card once, in a new order, each with up to three other cards'
    /// answers beside its own. Answers of about its length first: the one
    /// long answer among short ones gave itself away.
    /// With `only`, those cards alone are asked for.
    static func quiz(of cards: [StudyCard], only: Set<UUID>? = nil, using generator: inout some RandomNumberGenerator) -> [QuizQuestion] {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber || $0.isSymbol } }
        // "The queen" and "The queen." were two answers, one of them wrong.
        let answers = Dictionary(cards.map { (key($0.back), $0.back) }, uniquingKeysWith: { first, _ in first })
        guard answers.count >= 2 else { return [] }
        return cards.filter { only?.contains($0.id) ?? true }.shuffled(using: &generator).map { card in
            let others = answers.filter { $0.key != key(card.back) }.values.sorted {
                (abs($0.count - card.back.count), $0) < (abs($1.count - card.back.count), $1)
            }
            let wrong = others.prefix(6).shuffled(using: &generator).prefix(3)
            return QuizQuestion(card: card, choices: (wrong + [card.back]).shuffled(using: &generator))
        }
    }
}

/// Has a model make cards from a text or about a topic, and reads its reply.
nonisolated enum StudyCards {
    static let instructions = "You make flashcards for studying. Reply with the cards alone, in the format asked for, and nothing else."

    /// The cards written whole before a reply broke off: the last one may
    /// have been halfway.
    static func whole(in reply: String) -> [StudyCard] { Array(read(reply).dropLast()) }

    /// `known` are the questions there are already.
    static func prompt(topic: String, text: String?, count: Int, known: [String] = [], language: String? = nil) -> String {
        let subject = text.map { "from this text. Use only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n"
        return """
        Make \(count) flashcards \(subject)
        Rules:
        - One fact on each card, the most important first
        - A question that has one clear answer, and an answer of at most two short sentences
        - Each question makes sense without the text at hand, and doesn't give its answer away
        - To learn words of another language: "Q: to boil (Spanish)" and "A: hervir"
        - \(WritingLanguage.rule(language, of: text == nil ? "the topic" : "the text", isAsked: text == nil))\(known.isEmpty ? "" : "\n- Other facts than these cards ask for:\n" + known.suffix(80).map { "  - \($0)" }.joined(separator: "\n"))

        Format, for every card:
        Q: the question
        A: the answer
        """
    }

    /// As much of `text` as fits, from all through it: the start alone made
    /// ten cards about a book's preface.
    static func sample(of text: String, limit: Int, parts: Int = 6) -> String {
        guard text.count > limit, parts > 1, limit > parts else { return text }
        let characters = Array(text)
        let size = limit / parts
        let step = Double(characters.count - size) / Double(parts - 1)
        return (0..<parts).map { part in
            let start = Int(Double(part) * step)
            var piece = String(characters[start..<min(start + size, characters.count)])
            // From the next whole sentence or line on.
            if part > 0, let first = piece.firstIndex(where: { ".!?\n。".contains($0) }), piece.distance(from: piece.startIndex, to: first) < size / 2 {
                piece = String(piece[piece.index(after: first)...])
            }
            return piece.trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: "\n\n[…]\n\n")
    }

    private static let marker = try! NSRegularExpression(pattern:
        #"^\s*(?:[-*•#>]+\s*)?(?:\d{1,3}\s*[.):]\s*)?[*_]{0,3}(?:(q|question|front|въпрос|в|вопрос|frage|f|pregunta|p|domanda|d|pergunta|vraag|pytanie|问题?|問題?|質問)|(a|answer|back|отговор|о|ответ|antwort|respuesta|r|réponse|risposta|resposta|antwoord|odpowiedź|答案?|答え|回答))\s*(\d{0,3})\s*[*_]{0,3}\s*([:.\uFF1A])\s*[*_]{0,3}\s*(.*)$"#,
        options: [.caseInsensitive])
    /// The answer after its question, on the same line.
    private static let inline = try! NSRegularExpression(
        pattern: #"(?:\s[*_]{0,3}|(?<=\?)[*_]{0,3})(?:A|Answer|ANSWER|Back|Отговор|О|Ответ|Antwort|Respuesta|Réponse|Risposta|Resposta|答案?|答え)\s*[*_]{0,3}\s*[:\uFF1A]\s*[*_]{0,3}\s*(?=\S)"#)
    /// "Card 3:", over its question.
    private static let heading = try! NSRegularExpression(
        pattern: #"^[\s*_#>-]*(?:flash\s?card|card|карта|карточка|karteikarte|karte|carte|tarjeta|carta|scheda|cartão)\s*(?:#|№)?\s*\d{1,3}\s*[*_:.]*\s*$"#, options: .caseInsensitive)

    /// The cards in a reply: "Q: … A: …", however it's numbered or marked up,
    /// and where there are none, a table, JSON or a numbered list of them.
    static func read(_ reply: String) -> [StudyCard] {
        let reply = reply.strippingThinkBlocks
        let lines = reply.components(separatedBy: .newlines)
        for found in [labelled(lines), inTable(lines), inJSON(reply), numbered(lines)] {
            var seen = Set<String>()
            let cards = found.compactMap { front, back -> StudyCard? in
                let front = tidied(front), back = tidied(back)
                guard front.count > (front.unicodeScalars.contains { $0.value > 0x2E80 } ? 1 : 2), !back.isEmpty,
                      seen.insert(front.lowercased()).inserted else { return nil }
                return StudyCard(front: front, back: back)
            }
            if !cards.isEmpty { return cards }
        }
        return []
    }

    private static func labelled(_ lines: [String]) -> [(String, String)] {
        var cards: [(String, String)] = []
        var front = "", back = ""
        var isBack = false, hasDots = false
        func finish() {
            if !isBack, let match = inline.firstMatch(in: front, range: NSRange(front.startIndex..., in: front)), let mark = Range(match.range, in: front) {
                back = String(front[mark.upperBound...])
                front = String(front[..<mark.lowerBound])
            }
            if !front.isEmpty, !back.isEmpty { cards.append((front, back)) }
            (front, back, isBack) = ("", "", false)
        }
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            if let match = marker.firstMatch(in: line, range: range), let rest = Range(match.range(at: 5), in: line),
               let mark = Range(match.range(at: 4), in: line) {
                let isQuestion = match.range(at: 1).location != NSNotFound
                let label = Range(match.range(at: isQuestion ? 1 : 2), in: line).map { line[$0].lowercased() } ?? ""
                // "A. A. Milne" goes on with the answer, unless the question
                // had a dot after its letter too.
                let isLabel = line[mark] != "." || label.count > 1 || match.range(at: 3).length > 0 || label == "q" || !isQuestion && hasDots
                if isLabel, isQuestion {
                    finish()
                    front = String(line[rest])
                    hasDots = line[mark] == "."
                    continue
                } else if isLabel {
                    if !front.isEmpty {
                        isBack = true
                        back = String(line[rest])
                    }
                    continue
                }
            }
            guard !front.isEmpty else { continue }
            // The answer's second line. A blank one ends the card.
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.allSatisfy({ "-*_=`".contains($0) }) || heading.firstMatch(in: line, range: range) != nil {
                if isBack, !back.isEmpty { finish() }
            } else if isBack {
                back += (back.isEmpty ? "" : "\n") + text
            } else {
                front += " " + text
            }
        }
        finish()
        return cards
    }

    private static func inTable(_ lines: [String]) -> [(String, String)] {
        var rows: [[String]] = []
        for line in lines {
            guard let cells = ReplyText.cells(of: line) else { continue }
            // What's over the line is the head.
            if cells.isEmpty { rows = Array(rows.dropLast()) } else { rows.append(cells) }
        }
        return rows.compactMap { cells in
            // "1", "2" in a column of their own.
            let cells = cells.count > 2 && cells[0].allSatisfy { $0.isNumber || ".#".contains($0) } ? Array(cells.dropFirst()) : cells
            return cells.count >= 2 ? (cells[0], cells[1].replacingOccurrences(of: "<br>", with: "\n")) : nil
        }
    }

    private static func inJSON(_ reply: String) -> [(String, String)] {
        guard let start = reply.firstIndex(where: { "[{".contains($0) }), let end = reply.lastIndex(where: { "]}".contains($0) }), start < end,
              let whole = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) else { return [] }
        var cards: [(String, String)] = []
        func look(_ value: Any) {
            if let list = value as? [Any] { return list.forEach(look) }
            guard let object = value as? [String: Any] else { return }
            func text(_ keys: [String]) -> String? {
                keys.lazy.compactMap { key in object.first { $0.key.lowercased() == key }?.value as? String }.first
            }
            if let front = text(["question", "front", "q", "term"]), let back = text(["answer", "back", "a", "definition"]) {
                cards.append((front, back))
            } else {
                object.sorted { $0.key < $1.key }.forEach { look($0.value) }
            }
        }
        look(whole)
        return cards
    }

    private static let number = try! NSRegularExpression(pattern: #"^\s*(?:#+\s*)?[*_]{0,2}\d{1,3}[.)]\s+(.+)$"#)
    private static let dash = try! NSRegularExpression(pattern: #"(?:(?<=\?)|(?<=\?\*\*)|(?<=\*\*))\s*(?:[–—:→]|-+>?)\s+(?=\S)"#)

    /// "1. What do bees make?" with the answer under it or after a dash.
    private static func numbered(_ lines: [String]) -> [(String, String)] {
        var cards: [(String, String)] = []
        for line in lines {
            if let match = number.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let rest = Range(match.range(at: 1), in: line) {
                let text = String(line[rest])
                if let match = dash.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let mark = Range(match.range, in: text) {
                    cards.append((String(text[..<mark.lowerBound]), String(text[mark.upperBound...])))
                } else {
                    cards.append((text, ""))
                }
            } else if !cards.isEmpty {
                var text = line.trimmingCharacters(in: .whitespaces)
                for bullet in ["- ", "* ", "• ", "→ ", "-> "] where text.hasPrefix(bullet) { text = String(text.dropFirst(bullet.count)) }
                guard !text.isEmpty, line.first?.isWhitespace == true || cards[cards.count - 1].1.isEmpty else { continue }
                cards[cards.count - 1].1 += (cards[cards.count - 1].1.isEmpty ? "" : "\n") + text
            }
        }
        // Any numbered list looks like this: only of questions is it cards.
        return cards.count { $0.0.contains("?") } * 2 > cards.count ? cards : []
    }

    private static func tidied(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("**") || text.hasSuffix("__") {
            // Only the end of a pair that began in the marker.
            let mark = text.suffix(2)
            guard text.components(separatedBy: mark).count.isMultiple(of: 2) else { break }
            text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        for mark in ["**", "__"] where text.hasPrefix(mark) && text.hasSuffix(mark) && text.count > 4 && text.components(separatedBy: mark).count == 3 {
            text = String(text.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        // "*Q: What?*"
        if text.hasSuffix("*"), !text.hasSuffix("**"), text.count(where: { $0 == "*" }) == 1 { text.removeLast() }
        return text
    }
}
