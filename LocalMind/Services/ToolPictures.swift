//
//  ToolPictures.swift
//  LocalMind
//
//  The pictures and files a tool answers with: a screenshot of a web page, a
//  chart, a PDF.
//  They were thrown away, with a line to the model that one had come back,
//  so asking for a screenshot showed nothing to anyone.
//

import Foundation
import UniformTypeIdentifiers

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
            } else if block.type == "resource", let text = fileText(block) {
                lines.append(text)
            } else if let text = block.text {
                lines.append(text)
            }
        }
        return (lines.joined(separator: "\n"), pictures)
    }

    /// What a PDF, Word or other document sent as a file says. The model was
    /// told only that something had come back that isn't text.
    private static func fileText(_ block: MCPToolContent) -> String? {
        guard let data = block.data.flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }) else { return nil }
        let name = block.fileName ?? "file"
        var kind = (name as NSString).pathExtension.lowercased()
        if !DocumentImporter.supportedExtensions.contains(kind) {
            // "text/csv; charset=utf-8"
            let mime = block.mimeType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
            kind = mime.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? ""
            if mime == "application/rtf" { kind = "rtf" } // macOS knows only text/rtf
            if !DocumentImporter.supportedExtensions.contains(kind), mime?.hasPrefix("text/") == true { kind = "txt" }
        }
        guard DocumentImporter.supportedExtensions.contains(kind) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(kind)")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil,
              let text = DocumentImporter.extractText(from: file)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return "[The text of \(name)]\n\(text)"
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
