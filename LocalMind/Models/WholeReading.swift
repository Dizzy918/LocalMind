import Foundation

/// Reading a text too long for the model to the end: a part at a time, noting
/// what bears on the question, and answering from the notes. Only the
/// beginning reached the model otherwise, or a few passages from a document,
/// and "summarize this" was about those.
nonisolated struct WholeReading: Codable, Equatable, Sendable {
    /// Documents of the library to read, besides what's attached.
    var documentIDs: [UUID] = []
    /// What was noted. Kept with the message, so questions after it know the
    /// whole text too, and trying again doesn't read it again.
    var notes: String?

    /// How much is read at a time, with room for the instructions and the
    /// notes. More at once and small models skip most of it.
    static func partTokens(window: Int) -> Int { min(max(window * 55 / 100, 600), 6_000) }

    /// What the notes may come to for the answer.
    static func notesTokens(window: Int) -> Int { max(window * 45 / 100, 500) }

    static func partCount(tokens: Int, window: Int) -> Int {
        max(1, Int((Double(tokens) / Double(partTokens(window: window))).rounded(.up)))
    }

    /// `text` in parts of about `tokens`, each ending with a paragraph, a
    /// line, a sentence or at least a word where there is one. Nothing is
    /// left out.
    static func parts(of text: String, tokens limit: Int, estimate: (String) -> Int) -> [String] {
        let total = estimate(text)
        guard total > limit, limit > 0 else { return [text] }
        let characters = Array(text)
        // By the text's own average, then each part checked by itself: a
        // table or another alphabet costs more than the prose around it.
        let average = max(20, characters.count * limit / total)
        var parts: [String] = []
        var start = 0
        while start < characters.count {
            var size = min(average * 5 / 4, characters.count - start)
            while size > 20 {
                let cost = estimate(String(characters[start..<(start + size)]))
                if cost <= limit { break }
                size = max(20, min(size - 1, size * limit / cost * 98 / 100))
            }
            var end = start + size
            if end < characters.count { end = seam(in: characters, from: start + size * 6 / 10, to: end) ?? end }
            parts.append(String(characters[start..<end]))
            start = end
        }
        return parts
    }

    /// The last good place to stop between two positions.
    private static func seam(in characters: [Character], from: Int, to: Int) -> Int? {
        var line: Int?, sentence: Int?, word: Int?
        var index = to - 1
        while index > from {
            let character = characters[index], before = characters[index - 1]
            if character.isNewline {
                if before.isNewline { return index + 1 }
                line = line ?? index + 1
            } else if ".!?。！？".contains(before), character.isWhitespace || "。！？".contains(before) {
                sentence = sentence ?? index
            } else if character.isWhitespace {
                word = word ?? index + 1
            }
            index -= 1
        }
        return line ?? sentence ?? word
    }

    static let instructions = "You take notes on a long text, one part at a time, for someone who will answer a question from your notes alone. You write down only what the text says."

    static func prompt(part: String, number: Int, of count: Int, question: String) -> String {
        """
        This is part \(number) of \(count) of a long text:

        <part>
        \(part)
        </part>

        The question to be answered in the end: "\(question.prefix(1_000))"

        Note down everything in this part that helps to answer it: facts, names, figures and dates, exactly as they stand.
        - Short bullet points, in the language of the text
        - Don't answer the question and don't say what's missing: other parts are read too
        - If nothing in this part helps, write only: NOTHING
        """
    }

    static func shorteningPrompt(notes: String, question: String) -> String {
        """
        These are notes on a long text:

        <notes>
        \(notes)
        </notes>

        The question to be answered from them in the end: "\(question.prefix(1_000))"

        Write them again in half the length. Put together what belongs together and keep every name, figure and date that matters for the question. Bullet points only.
        """
    }

    /// The notes in a reply; nil when there was nothing to note.
    static func read(_ reply: String) -> String? {
        let text = reply.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: "-*•_.\"'` \n"))
        guard !bare.isEmpty, bare.uppercased() != "NOTHING" else { return nil }
        return text
    }

    /// The notes of all the parts, in order, saying how far into the text
    /// each was.
    static func joined(_ notes: [String?]) -> String {
        guard notes.count > 1 else { return notes.first.flatMap { $0 } ?? "" }
        return notes.enumerated().compactMap { index, note in
            note.map { "Part \(index + 1) of \(notes.count):\n\($0)" }
        }.joined(separator: "\n\n")
    }

    /// The message as the model gets it once the text has been read.
    static func question(_ typed: String, notes: String, on names: [String]) -> String {
        let whose = names.isEmpty ? "the text" : names.joined(separator: ", ")
        let found = notes.isEmpty ? "(Nothing in it bears on the question.)" : notes
        return """
        <notes>
        \(found)
        </notes>

        These are complete notes on all of \(whose), which was read from beginning to end for the question below. Answer from them, as if you had read it yourself, without mentioning notes or parts.

        \(typed)
        """
    }
}
