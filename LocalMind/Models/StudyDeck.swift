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

    mutating func answer(_ reply: Reply, now: Date = Date()) {
        step = step(after: reply)
        // One not known comes back in the same sitting.
        due = step == 0 ? now.addingTimeInterval(60) : now.addingTimeInterval(Self.days[step] * 86_400)
    }

    /// "tomorrow", for the button that sets it.
    func wait(after reply: Reply) -> String {
        let days = Int(Self.days[step(after: reply)])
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

    func due(at now: Date = Date()) -> [StudyCard] {
        cards.filter { $0.due <= now }.sorted { $0.due < $1.due }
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
    static func quiz(of cards: [StudyCard], using generator: inout some RandomNumberGenerator) -> [QuizQuestion] {
        let answers = Set(cards.map(\.back))
        guard answers.count >= 2 else { return [] }
        return cards.shuffled(using: &generator).map { card in
            let others = answers.subtracting([card.back]).sorted {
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

    static func prompt(topic: String, text: String?, count: Int) -> String {
        let subject = text.map { "from this text. Use only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n"
        return """
        Make \(count) flashcards \(subject)
        Rules:
        - One fact on each card, the most important first
        - A question that has one clear answer, and an answer of at most two short sentences
        - Each question makes sense without the text at hand
        - Write in the language of \(text == nil ? "the topic" : "the text")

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

    private static let marker = try? NSRegularExpression(pattern:
        #"^\s*(?:[-*•#>]+\s*)?(?:\d{1,3}\s*[.):]\s*)?[*_]{0,3}(?:(q|question|front|въпрос|в|вопрос|frage|f|pregunta|p|domanda|d)|(a|answer|back|отговор|о|ответ|antwort|respuesta|r|réponse|risposta))\s*\d{0,3}\s*[*_]{0,3}\s*[:：.]\s*[*_]{0,3}\s*(.*)$"#,
        options: [.caseInsensitive])

    /// The cards in a reply: "Q: … A: …", however it's numbered or marked up.
    static func read(_ reply: String) -> [StudyCard] {
        var cards: [StudyCard] = []
        var front = "", back = ""
        var isBack = false
        func finish() {
            let question = tidied(front), answer = tidied(back)
            if question.count > 2, !answer.isEmpty, !cards.contains(where: { $0.front.lowercased() == question.lowercased() }) {
                cards.append(StudyCard(front: question, back: answer))
            }
            (front, back, isBack) = ("", "", false)
        }
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..., in: line)
            if let match = marker?.firstMatch(in: line, range: range), let rest = Range(match.range(at: 3), in: line) {
                if match.range(at: 1).location != NSNotFound {
                    finish()
                    front = String(line[rest])
                } else if !front.isEmpty {
                    isBack = true
                    back = String(line[rest])
                }
            } else if !front.isEmpty {
                // The answer's second line. A blank one ends the card.
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.isEmpty || text.allSatisfy({ "-*_=`".contains($0) }) {
                    if isBack, !back.isEmpty { finish() }
                } else if isBack {
                    back += (back.isEmpty ? "" : "\n") + text
                } else {
                    front += " " + text
                }
            }
        }
        finish()
        return cards
    }

    private static func tidied(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("**") || text.hasSuffix("__") {
            // Only the end of a pair that began in the marker.
            let mark = text.suffix(2)
            guard text.components(separatedBy: mark).count.isMultiple(of: 2) else { break }
            text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}
