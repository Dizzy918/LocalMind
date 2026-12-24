import Foundation

/// The questions offered under an answer, as a model gives them.
nonisolated enum FollowUpQuestions {
    static let settingKey = "suggestsFollowUps"
    static let most = 3

    static let instructions = "You suggest what someone could ask next. Reply with three short questions, one on each line, nothing else."

    static func prompt(question: String, answer: String) -> String {
        """
        Someone asked:
        "\(question.prefix(500))"

        And was told:
        "\(answer.prefix(2000))"

        Write the three questions they'd most likely ask next.
        - Each on its own line, under 10 words, as they'd type it themselves
        - In the language of the question above
        - About the topic, going further than the answer did
        - No numbering, no quotes, no preamble
        """
    }

    /// Whether an answer is one to go on from: not a greeting, a notice, one
    /// cut short, or one that asked something back.
    static func suit(_ message: ChatMessage) -> Bool {
        guard message.role == .assistant, !message.isFailureNotice, !message.wasStopped, message.stoppedAtLengthLimit != true else { return false }
        let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last else { return false }
        return text.count >= 160 && !"?？؟;".contains(last)
    }

    /// The questions in a reply, without its numbers, bullets and quotes.
    /// Small models add a line of their own before them, or answer instead.
    static func read(_ reply: String, after question: String = "") -> [String] {
        var found: [String] = []
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            var text = line.trimmingCharacters(in: .whitespaces)
            if let marker = text.range(of: #"^(?:[-*•–]|\(?\d{1,2}[.):])\s*"#, options: .regularExpression) {
                text.removeSubrange(marker)
            }
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”„«»*_` "))
            guard let end = text.last, "?？؟;".contains(end), (4...110).contains(text.count),
                  text.lowercased() != asked, !found.contains(where: { $0.lowercased() == text.lowercased() }) else { continue }
            found.append(text)
            if found.count == most { break }
        }
        return found
    }
}
