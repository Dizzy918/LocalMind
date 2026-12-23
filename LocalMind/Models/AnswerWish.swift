//
//  AnswerWish.swift
//  LocalMind
//
//  What to do differently when an answer is asked for again. Regenerate only
//  rolled the dice: a shorter answer took another message, which left the
//  long one in the chat and in everything the model read from then on.
//

import SwiftUI

nonisolated enum AnswerWish: Hashable, Sendable {
    case shorter, moreDetailed, simpler
    /// Asks this model, for this one answer.
    case model(String)

    static let styles: [AnswerWish] = [.shorter, .moreDetailed, .simpler]

    var title: String {
        switch self {
        case .shorter: "Shorter"
        case .moreDetailed: "More Detailed"
        case .simpler: "In Simpler Words"
        case .model(let name): name
        }
    }

    /// Goes with the question to the model, not into the chat.
    var instruction: String? {
        switch self {
        case .shorter: "(Keep the answer short: only what matters most.)"
        case .moreDetailed: "(Answer in detail, with the reasons and an example where it helps.)"
        case .simpler: "(Answer in plain, everyday words, and explain any term that can't be avoided.)"
        case .model: nil
        }
    }

    var model: String? {
        if case .model(let name) = self { name } else { nil }
    }

    /// The messages with the wish under the question they end with.
    func added(to messages: [ChatMessage]) -> [ChatMessage] {
        guard let instruction, let question = messages.lastIndex(where: { $0.role == .user }) else { return messages }
        var messages = messages
        let text = messages[question].content
        messages[question].content = text.isEmpty ? instruction : text + "\n\n" + instruction
        return messages
    }
}

/// Right-click an answer → Regenerate As.
struct RegenerateAsMenu: View {
    /// The models that could write it instead.
    let models: [String]
    let regenerate: (AnswerWish) -> Void

    var body: some View {
        Menu {
            ForEach(AnswerWish.styles, id: \.self) { wish in
                Button(wish.title) { regenerate(wish) }
            }
            if !models.isEmpty {
                Section("With Another Model") {
                    ForEach(models, id: \.self) { model in
                        Button(model) { regenerate(.model(model)) }
                    }
                }
            }
        } label: {
            Label("Regenerate As", systemImage: "wand.and.stars")
        }
    }
}
