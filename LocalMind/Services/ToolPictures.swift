//
//  ToolPictures.swift
//  LocalMind
//
//  The pictures a tool answers with: a screenshot of a web page, a chart.
//  They were thrown away, with a line to the model that one had come back,
//  so asking for a screenshot showed nothing to anyone.
//

import Foundation

nonisolated enum ToolPictures {
    /// The most kept of one call, and the most the model gets at a time:
    /// each takes a good part of what it reads at once.
    static let maximum = 4

    /// What a call returned: its text, with a word for each picture, and the
    /// pictures at the size a model reads.
    @concurrent
    static func read(_ content: [MCPToolContent], modelSees: Bool) async -> (text: String, pictures: [Data]) {
        var pictures: [Data] = []
        var lines: [String] = []
        for block in content {
            if block.type == "image" || block.mimeType?.hasPrefix("image/") == true, pictures.count < maximum,
               let data = block.data.flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }),
               let picture = ModelImage.jpegData(from: data) {
                pictures.append(picture)
                lines.append(modelSees
                    ? "[Picture \(pictures.count), which you and the user can both see]"
                    : "[A picture. The user can see it with your answer. You can't: this model doesn't read pictures.]")
            } else if let text = block.text {
                lines.append(text)
            }
        }
        return (lines.joined(separator: "\n"), pictures)
    }

    /// `messages` with only the newest tool pictures still in them. A browser
    /// tool can return one at every step.
    static func keepingNewest(_ messages: [ChatMessage]) -> [ChatMessage] {
        var left = maximum
        var kept = messages
        for index in messages.indices.reversed() where messages[index].role == .tool && !messages[index].images.isEmpty {
            kept[index].images = Array(messages[index].images.suffix(left))
            left -= kept[index].images.count
        }
        return kept
    }
}
