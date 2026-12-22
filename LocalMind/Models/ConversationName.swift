//
//  ConversationName.swift
//  LocalMind
//
//  A chat's icon and title, as a model gives them in one reply. They were
//  two requests, one after the other right behind the first answer, and a
//  second question had to wait for both.
//

import Foundation

nonisolated struct ConversationName: Equatable, Sendable {
    var emoji: String?
    var title: String?

    static let instructions = "You name conversations. Reply with one emoji and a short title on one line, nothing else."

    static func prompt(for question: String) -> String {
        """
        Name a conversation that starts with this message:

        "\(question)"

        Rules:
        - One line: one emoji for the topic, a space, then a title of 3-6 words
        - Write the title in the language of the message
        - Be specific to the topic, not generic (e.g. "🐍 Python Sorting Algorithm Help" not "💻 Coding Question")
        - No quotes, no punctuation at the end, no preamble
        - If the message asks about a specific thing, name that thing
        """
    }

    init(reply: String) {
        // Not from a reasoning model's thinking, which can mention several.
        let answer = reply.strippingThinkBlocks
        emoji = answer.first(where: Self.isEmoji).map(String.init)
        title = Self.title(in: answer)
    }

    static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else { return false }
        return first.properties.isEmoji && first.value > 0x23F
    }

    /// The title in a model's reply, or nil if there isn't a usable one.
    /// A reasoning model's reply starts with its thinking, whose first line
    /// ("<think>") used to become the chat's title.
    static func title(in response: String) -> String? {
        var title = response.strippingThinkBlocks
            .components(separatedBy: .newlines)
            .map { line in
                String(line.drop { isEmoji($0) || $0.isWhitespace }).trimmingCharacters(in: .whitespaces)
            }
            .first { !$0.isEmpty } ?? ""
        for prefix in ["Title: ", "title: ", "Title - ", "**Title:** "] where title.hasPrefix(prefix) {
            title = String(title.dropFirst(prefix.count))
        }
        // Quotes and markdown emphasis the prompt asked the model to leave
        // out, around the title or inside it ("Planning a **Kyoto** Trip").
        title = MarkdownPlainText.inline(title)
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’*_#`").union(.whitespaces))
        if title.hasSuffix(".") { title.removeLast() }
        guard !title.isEmpty, title.count <= 60 else { return nil }
        return title
    }
}
