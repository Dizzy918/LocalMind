//
//  ToolResultFitting.swift
//  LocalMind
//

import Foundation

/// Shortens what tools returned to what the model can read.
///
/// A web page or a file comes back whole, often several times the size of the
/// context window. Ollama makes room by dropping the oldest messages, so the
/// question went first and the model answered about a page it no longer knew
/// why it had read. The transcript in the chat keeps every result in full.
nonisolated enum ToolResultFitting {
    /// Tokens kept free for the answer, as when a chat is first fitted.
    private static let answerReserve = 1024
    /// The least the results get together, however full the window is.
    private static let minimumBudget = 256
    static let note = "\n\n[Cut short: the rest doesn't fit in the context window. Ask the tool for a smaller part if you need more.]"

    /// `messages` with the tool results among them sharing the room that's
    /// left in `window`. Short ones stay whole; only the long ones are cut.
    static func fitted(_ messages: [ChatMessage], promptTokens: Int, window: Int) -> [ChatMessage] {
        let results = messages.indices.filter { messages[$0].role == .tool }
        guard !results.isEmpty else { return messages }

        // Everything from the question on has to stay. What came before it
        // is what the server drops first, so results may take its room, up
        // to half the window.
        let question = messages.lastIndex { $0.role == .user } ?? messages.startIndex
        var history = 0
        var current = 0
        for index in messages.indices {
            guard messages[index].role != .tool else {
                current += messages[index].images.count * ChatGenerationService.imageTokenCost
                continue
            }
            if index < question { history += cost(of: messages[index]) } else { current += cost(of: messages[index]) }
        }
        let room = window - min(answerReserve, window / 4) - promptTokens - current
        let budget = max(minimumBudget, room - history, min(room, window / 2))

        let costs = results.map { (index: $0, tokens: quickEstimate(messages[$0].content)) }
        guard costs.reduce(0, { $0 + $1.tokens }) > budget else { return messages }

        var fitted = messages
        var remaining = budget
        var left = costs.count
        // Shortest first: what a short result doesn't use goes to the others.
        for result in costs.sorted(by: { $0.tokens < $1.tokens }) {
            let share = remaining / left
            if result.tokens > share {
                fitted[result.index].content = clipped(messages[result.index].content, toTokens: share)
            }
            remaining -= min(result.tokens, share)
            left -= 1
        }
        return fitted
    }

    /// `texts` quoted in one prompt, such as the answers a moderator judges,
    /// sharing the room `promptTokens` leaves in `window`. The server cuts an
    /// overlong prompt from its start, so what it lost was the question and
    /// the first answer. A nil window is one LocalMind can't know: nothing
    /// is cut.
    static func sharing(_ texts: [String], promptTokens: Int, window: Int?) -> [String] {
        guard let window, !texts.isEmpty else { return texts }
        let costs = texts.indices.map { (index: $0, tokens: quickEstimate(texts[$0])) }
        var remaining = max(minimumBudget, window - min(answerReserve, window / 4) - promptTokens)
        guard costs.reduce(0, { $0 + $1.tokens }) > remaining else { return texts }

        var shared = texts
        var left = costs.count
        for cost in costs.sorted(by: { $0.tokens < $1.tokens }) {
            let share = remaining / left
            if cost.tokens > share {
                shared[cost.index] = clipped(texts[cost.index], toTokens: share, note: "\n[Cut short to fit the context window.]")
            }
            remaining -= min(cost.tokens, share)
            left -= 1
        }
        return shared
    }

    /// `message` with its attached files cut to the room `promptTokens`
    /// leaves in `window`, and its words kept whole.
    static func fittingFiles(in message: String, promptTokens: Int, window: Int?) -> String {
        let parts = ComposerAttachment.split(message)
        guard window != nil, !parts.attachments.isEmpty else { return message }
        let texts = parts.attachments.map(\.text)
        let fitted = sharing(
            texts, promptTokens: promptTokens + TokenEstimator.estimate(parts.text) + 20 * texts.count, window: window
        )
        guard fitted != texts else { return message }
        return ComposerAttachment.message(
            text: parts.text,
            attachments: zip(parts.attachments, fitted).map { ComposerAttachment(name: $0.name, fullText: $1) }
        )
    }

    /// `message` with its attached files cut so that it's `tokens` long.
    static func fittingFiles(in message: String, toTokens tokens: Int) -> String {
        // The window that has this much left beside the answer.
        let window = tokens < answerReserve * 3 ? tokens * 4 / 3 : tokens + answerReserve
        return fittingFiles(in: message, promptTokens: 0, window: window)
    }

    /// The start of `text`, about `tokens` long, with a note that it was cut.
    static func clipped(_ text: String, toTokens tokens: Int, note: String = ToolResultFitting.note) -> String {
        let total = quickEstimate(text)
        guard total > tokens else { return text }
        var kept = text.prefix(Int(Double(text.count) * Double(tokens) / Double(total)))
        // The start can be denser than the whole, such as a table before prose.
        while kept.count > 1, TokenEstimator.estimate(String(kept)) > tokens {
            kept = kept.prefix(kept.count * 9 / 10)
        }
        return String(kept) + note
    }

    /// What offering `tools` costs: their names, descriptions and schemas.
    static func cost(of tools: [AITool]) -> Int {
        tools.reduce(0) { total, tool in
            let schema = tool.inputSchema.jsonValue
            let data = JSONSerialization.isValidJSONObject(schema) ? try? JSONSerialization.data(withJSONObject: schema) : nil
            let parameters = data.map { TokenEstimator.estimate(String(decoding: $0, as: UTF8.self)) } ?? 0
            return total + TokenEstimator.estimate(tool.name) + TokenEstimator.estimate(tool.description) + parameters + 20
        }
    }

    /// A note for the servers' settings when describing the tools takes more
    /// than a third of what the model reads at once. nil while it doesn't, or
    /// for a server that doesn't say how much its model reads.
    static func toolsNote(count: Int, tokens: Int, window: Int, backend: AIBackend, isWindowKnown: Bool = true) -> String? {
        let window = backend == .appleFoundationModels ? min(window, AppleIntelligence.contextWindow) : window
        guard backend != .none, isWindowKnown, count > 0, tokens > window / 3 else { return nil }
        let size = ComposerAttachment.roundedThousands(tokens)
        let whole = ComposerAttachment.roundedThousands(window)
        let advice = switch backend {
        case .ollama: "Turn off the ones you don't use, or raise the context window in Settings → Chat."
        case .openAICompatible: "Turn off the ones you don't use, or load the model with a longer context in its server."
        default: "Turn off the ones you don't use."
        }
        return "Describing \(count == 1 ? "this tool" : "these \(count) tools") to the model takes about \(size) of the \(whole) tokens it reads at once, which leaves less for your chat. \(advice)"
    }

    private static func cost(of message: ChatMessage) -> Int {
        TokenEstimator.estimate(message.content)
            + (message.toolCalls ?? []).reduce(0) { $0 + TokenEstimator.estimate($1.arguments) + 10 }
            + message.images.count * ChatGenerationService.imageTokenCost
    }

    /// The estimate, taken from the first part of a very long text: counting
    /// the words of a few megabytes would hold the answer up.
    private static func quickEstimate(_ text: String) -> Int {
        let sample = text.prefix(20_000)
        let tokens = TokenEstimator.estimate(String(sample))
        guard sample.endIndex < text.endIndex else { return tokens }
        return Int(Double(tokens) * Double(text.utf8.count) / Double(max(1, sample.utf8.count)))
    }
}
