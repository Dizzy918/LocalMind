//
//  MCPPrompt.swift
//  LocalMind
//
//  A prompt an MCP server offers: its author's own way of asking for what
//  the server is good at. They come up under "/" beside the saved ones.
//

import Foundation

nonisolated struct MCPPrompt: Sendable, Equatable, Identifiable {
    struct Argument: Sendable, Equatable {
        let name: String
        let title: String?
        let description: String?
        let isRequired: Bool
    }

    let server: String
    /// The server's name for it, and the one to show.
    let name: String
    let title: String
    let description: String
    let arguments: [Argument]

    var id: String { "\(server)/\(name)" }

    init?(server: String, _ listed: [String: Any]) {
        guard let name = listed["name"] as? String, !name.isEmpty else { return nil }
        self.server = server
        self.name = name
        let given = (listed["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = given.isEmpty ? MCPQuestion.readable(name) : given
        description = (listed["description"] as? String ?? "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        arguments = (listed["arguments"] as? [[String: Any]] ?? []).compactMap { argument in
            guard let name = argument["name"] as? String else { return nil }
            return Argument(
                name: name, title: argument["title"] as? String, description: argument["description"] as? String,
                isRequired: argument["required"] as? Bool ?? false
            )
        }
    }

    /// What has to be known before it can be had, as a form; nil for nothing.
    var question: MCPQuestion? {
        guard !arguments.isEmpty else { return nil }
        return MCPQuestion(server: server, message: title, fields: arguments.map {
            MCPQuestion.Field(
                name: $0.name, label: $0.title ?? MCPQuestion.readable($0.name), details: $0.description,
                kind: .text(nil, length: 0...Int.max), isRequired: $0.isRequired, start: .text("")
            )
        })
    }

    /// The words of a `prompts/get` answer. nil when it has none, such as
    /// one that is only a picture.
    static func text(of result: Any) -> String? {
        let messages = (result as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        let texts = messages.compactMap { message -> String? in
            let content = message["content"] as? [String: Any]
            return content?["text"] as? String ?? (content?["resource"] as? [String: Any])?["text"] as? String
        }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}

/// What "/" offers: a saved prompt, or a server's.
nonisolated enum OfferedPrompt: Identifiable, Equatable {
    case saved(PromptSnippet)
    case server(MCPPrompt)

    var id: String {
        switch self {
        case .saved(let snippet): snippet.id.uuidString
        case .server(let prompt): prompt.id
        }
    }

    var title: String {
        switch self {
        case .saved(let snippet): snippet.title
        case .server(let prompt): prompt.title
        }
    }

    var detail: String {
        switch self {
        case .saved(let snippet): snippet.text
        case .server(let prompt): prompt.description.isEmpty ? prompt.server : "\(prompt.server): \(prompt.description)"
        }
    }

    /// Your own first. A server's is found by the server's name too.
    static func matching(slashCommand input: String, saved: [PromptSnippet], servers: [MCPPrompt], limit: Int = 6) -> [OfferedPrompt] {
        let own = PromptSnippet.matching(slashCommand: input, in: saved, limit: limit)
        let theirs = servers.filter { prompt in
            let named = PromptSnippet(title: "\(prompt.title) \(prompt.server)", text: "")
            return !PromptSnippet.matching(slashCommand: input, in: [named]).isEmpty
        }
        return own.map(OfferedPrompt.saved) + theirs.prefix(limit - own.count).map(OfferedPrompt.server)
    }
}
