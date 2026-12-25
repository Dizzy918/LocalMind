//
//  AgentOutline.swift
//  LocalMind
//

import Foundation
import NaturalLanguage

/// An agent, or a tool, as a model writes it from a description. Good
/// instructions are the hard part of making one, and most people were left
/// with an empty box to write them in.
nonisolated struct AgentOutline: Equatable, Sendable {
    var name = ""
    var emoji = ""
    var tagline = ""
    var instructions = ""

    static let system = """
    You set up AI assistants. From a short description you write what an assistant is called and the instructions it will follow.
    Reply in exactly this form, with these four labels:
    Name: one to three words
    Emoji: one emoji that fits
    Tagline: what it is for, in at most eight words
    Instructions: 60 to 130 words told to the assistant. Call the assistant "you" and whoever writes to it "the user". Say what it is, what it does with a message step by step, what form its answers take, and what it doesn't do. Keep to what the description asks for; don't make up limits. Plain sentences, no headings.
    Write nothing before or after that.
    """

    /// Asks for a new one, or for `current` to be changed.
    static func question(_ wish: String, changing current: AgentOutline? = nil) -> String {
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current, !current.instructions.isEmpty else {
            return "The description: \(wish)\n\nKeep the labels in English and write the rest in \(languageName(of: wish) ?? "the language of the description")."
        }
        return """
        The assistant as it is now:
        Name: \(current.name)
        Emoji: \(current.emoji)
        Tagline: \(current.tagline)
        Instructions: \(current.instructions)

        What to change: \(wish)

        Write it again with that changed and everything else kept, whatever its length. Keep the labels in English and the rest in \(languageName(of: current.instructions) ?? "the language it's in").
        """
    }

    /// "Bulgarian". Told only to keep to the description's language, small
    /// models answered in English.
    static func languageName(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1_000)))
        guard let (language, sure) = recognizer.languageHypotheses(withMaximum: 1).first, sure >= 0.6 else { return nil }
        return Locale(identifier: "en").localizedString(forIdentifier: language.rawValue)
    }

    /// What there is of it in a reply, finished or still coming in.
    init(reading reply: String) {
        var field: String?
        var found: [String: [String]] = [:]
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            if let (label, rest) = Self.labelled(line), found[label] == nil {
                field = label
                found[label] = rest.isEmpty ? [] : [rest]
            } else if let field, field == "instructions" || found[field]?.isEmpty == true {
                found[field, default: []].append(line)
            }
        }
        func text(_ label: String) -> String {
            (found[label] ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func short(_ label: String) -> String {
            text(label).trimmingCharacters(in: CharacterSet(charactersIn: " *_\"“”„«»`"))
        }
        name = String(short("name").prefix(40))
        // Some give two, or a word along with it.
        emoji = short("emoji").first { $0.unicodeScalars.contains { $0.properties.isEmoji && $0.value > 0xFF } }.map(String.init) ?? ""
        tagline = short("tagline")
        while tagline.hasSuffix(".") { tagline.removeLast() }
        instructions = text("instructions")
        // A code block around the whole reply.
        if instructions.hasSuffix("```") { instructions = String(instructions.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    init(name: String = "", emoji: String = "", tagline: String = "", instructions: String = "") {
        (self.name, self.emoji, self.tagline, self.instructions) = (name, emoji, tagline, instructions)
    }

    /// "**Name:** Chef" as ("name", "Chef").
    private static func labelled(_ line: String) -> (String, String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let marks = CharacterSet(charactersIn: " *_#`-\t")
        let label = line[..<colon].trimmingCharacters(in: marks).lowercased()
        guard ["name", "emoji", "tagline", "instructions"].contains(label) else { return nil }
        var rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("**") { rest = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        return (label, rest)
    }
}
