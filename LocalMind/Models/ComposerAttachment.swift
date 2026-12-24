//
//  ComposerAttachment.swift
//  LocalMind
//
//  A file's text waiting in the message box. It used to be pasted into the
//  box itself, so dropping a PDF buried what you were typing under pages of
//  its text; now it waits as a chip and is sent ahead of the typed message,
//  in the "📄 name:" form a message shows folded.
//

import Foundation

nonisolated struct ComposerAttachment: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    let name: String
    let text: String
    /// Roughly what the text costs a model. Worked out once: the chips are
    /// redrawn with every keystroke in the message box.
    let tokenEstimate: Int
    /// "120 lines", shown on the chip; worked out once for the same reason.
    let sizeLabel: String
    /// The file or web page the text came from, so the whole of it can go
    /// into the knowledge base instead; nil for pasted text.
    var source: URL?

    private enum CodingKeys: String, CodingKey { case id, name, text, source }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        text = try container.decode(String.self, forKey: .text)
        source = try container.decodeIfPresent(URL.self, forKey: .source)
        tokenEstimate = TokenEstimator.estimate(text)
        sizeLabel = AttachmentBlockView.size(of: text)
    }

    /// Longest text attached to one message. A whole book would swamp any
    /// model's context; the knowledge base is the place for those.
    static let characterLimit = 100_000

    init(name: String, fullText: String, source: URL? = nil) {
        self.name = name
        self.source = source
        if fullText.count > Self.characterLimit {
            text = String(fullText.prefix(Self.characterLimit))
                + "\n[… \(fullText.count - Self.characterLimit) more characters not included]"
        } else {
            text = fullText
        }
        tokenEstimate = TokenEstimator.estimate(text)
        sizeLabel = AttachmentBlockView.size(of: text)
    }

    /// Most files read from a dropped folder. A project folder's files are
    /// read until the attachment is full; this stops a huge folder from being
    /// read whole only to be cut down.
    static let folderFileLimit = 60

    /// A dropped folder as one attachment: each file's text under its path
    /// in the folder.
    static func folder(named name: String, files: [(path: String, text: String)], skipped: Int = 0, source: URL? = nil) -> ComposerAttachment {
        var text = files.map { "── \($0.path) ──\n\($0.text)" }.joined(separator: "\n\n")
        if skipped > 0 {
            text += "\n\n[… \(skipped) more file\(skipped == 1 ? "" : "s") not included]"
        }
        let count = "\(files.count) file\(files.count == 1 ? "" : "s")"
        return ComposerAttachment(name: "\(name) (\(count))", fullText: text, source: source)
    }

    /// `attachment` added to the waiting ones. The same file or page dropped
    /// again takes the earlier one's place, read afresh, instead of going
    /// twice.
    static func adding(_ attachment: ComposerAttachment, to waiting: [ComposerAttachment]) -> [ComposerAttachment] {
        guard let source = attachment.source,
              let index = waiting.firstIndex(where: { $0.source == source }) else {
            return waiting + [attachment]
        }
        var updated = waiting
        updated[index] = attachment
        return updated
    }

    /// Where `file` sits in `folder` ("Sources/main.swift"), or its name
    /// if it isn't inside it.
    static func relativePath(of file: URL, in folder: URL) -> String {
        let folderPath = folder.standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        guard filePath.hasPrefix(folderPath + "/") else { return file.lastPathComponent }
        return String(filePath.dropFirst(folderPath.count + 1))
    }

    /// All of `text`, however long, for a question it's read to the end for.
    static func whole(name: String, text: String) -> ComposerAttachment {
        ComposerAttachment(name: name, sentText: text)
    }

    /// One already cut to size: a sent message's attachment, taken back.
    private init(name: String, sentText: String) {
        self.name = name
        text = sentText
        tokenEstimate = TokenEstimator.estimate(sentText)
        sizeLabel = AttachmentBlockView.size(of: sentText)
    }

    /// A note under the chips when files are longer than the model reads at
    /// once, which otherwise only showed as an answer about part of them.
    /// nil when they fit, or for a server that doesn't say what it is.
    static func contextWarning(attachmentTokens: Int, contextLength: Int, backend: AIBackend, serverWindow: Int? = nil,
                               isModelsLimit: Bool = false) -> String? {
        let window: Int
        switch backend {
        case .ollama: window = contextLength
        case .appleFoundationModels: window = min(contextLength, AppleIntelligence.contextWindow)
        case .openAICompatible:
            guard let serverWindow else { return nil }
            window = serverWindow
        case .none: return nil
        }
        // What's left once the answer has room, as when the chat is sent.
        guard attachmentTokens > max(512, window - 1024) else { return nil }
        let size = "These files come to about \(roundedThousands(attachmentTokens)) tokens, more than the \(roundedThousands(window)) the model reads at once, so only part of them will reach it."
        let knowledgeBase = "the knowledge base, which sends only the passages a question needs"
        if backend == .appleFoundationModels {
            return "\(size) Add them to \(knowledgeBase), or use a model on Ollama."
        }
        if backend == .openAICompatible {
            return "\(size) Load the model with a longer context in its server, or add them to \(knowledgeBase)."
        }
        // Raising the setting does nothing for a model made to read this much.
        if isModelsLimit { return "\(size) Use a model that reads more, or add them to \(knowledgeBase)." }
        return "\(size) Raise the context window in Settings → Chat → Generation Parameters, or add them to \(knowledgeBase)."
    }

    /// "25K", or the number itself below a thousand.
    static func roundedThousands(_ tokens: Int) -> String {
        tokens < 1000 ? "\(tokens)" : "\(Int((Double(tokens) / 1000).rounded()))K"
    }

    /// A paste at least this long into the message box waits as a chip
    /// instead: pages of a log or an article made the box itself crawl and
    /// buried what you were asking.
    static let pasteThreshold = 10_000
    static let pastedTextName = "Pasted text"

    var isPastedText: Bool { name == Self.pastedTextName }

    /// What "Put in Message Box" puts back: pasted text as it was pasted, a
    /// file as it would be sent.
    var editableText: String { isPastedText ? text : messageText }

    /// The attachment as it's sent: its name, then its text in a fence that
    /// nothing inside it can close.
    var messageText: String { "📄 \(name):\n\(MarkdownFence.fenced(text))" }

    /// What's sent: each attachment, then the typed text. The question goes
    /// last: models answer a long document better with the question after
    /// it, and a local server that has to cut an over-long prompt cuts from
    /// the front, which used to take the question with it.
    static func message(text: String, attachments: [ComposerAttachment]) -> String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (attachments.map(\.messageText) + [typed].filter { !$0.isEmpty })
            .joined(separator: "\n\n")
    }

    /// A sent message taken apart again, the reverse of `message`, so a
    /// recalled prompt's files come back as chips rather than as pages of
    /// fenced text. Files after the text, as messages were sent before files
    /// went first, come apart too. Anything else is all text.
    static func split(_ content: String) -> (text: String, attachments: [ComposerAttachment]) {
        let lines = content.components(separatedBy: "\n")
        var leading: [ComposerAttachment] = []
        var index = 0
        while let (next, end) = attachmentStarting(in: lines[...], at: index) {
            leading.append(next)
            if end == lines.count { return ("", leading) }
            // Text right under a fence isn't how a message is put together.
            guard lines[end].isEmpty else {
                leading = []
                break
            }
            index = end + 1
        }
        if !leading.isEmpty {
            return (lines[index...].joined(separator: "\n"), leading)
        }
        for start in lines.indices where start == 0 || lines[start - 1].isEmpty {
            guard let attachments = trailingAttachments(in: lines[start...]) else { continue }
            let typed = start == 0 ? "" : lines[..<(start - 1)].joined(separator: "\n")
            return (typed, attachments)
        }
        return (content, [])
    }

    /// The attachments `lines` consist of, one after another with a blank
    /// line between; nil if anything else is there.
    private static func trailingAttachments(in lines: ArraySlice<String>) -> [ComposerAttachment]? {
        var found: [ComposerAttachment] = []
        var index = lines.startIndex
        while index < lines.endIndex {
            guard let (next, end) = attachmentStarting(in: lines, at: index) else { return nil }
            found.append(next)
            index = end
            if index < lines.endIndex {
                guard lines[index].isEmpty, index + 1 < lines.endIndex else { return nil }
                index += 1
            }
        }
        return found.isEmpty ? nil : found
    }

    /// The attachment starting at `index`, a "📄 name:" line and its fence,
    /// and the index of the line after its closing fence.
    private static func attachmentStarting(in lines: ArraySlice<String>, at index: Int) -> (ComposerAttachment, Int)? {
        guard index + 1 < lines.endIndex,
              lines[index].hasPrefix("📄 "),
              let name = MessageMarkdownView.attachmentName(in: lines[index]) else { return nil }
        let fence = lines[index + 1]
        guard fence.count >= 3, fence.allSatisfy({ $0 == "`" }),
              let close = lines[(index + 2)...].firstIndex(of: fence) else { return nil }
        let text = lines[(index + 2)..<close].joined(separator: "\n")
        return (ComposerAttachment(name: name, sentText: text), close + 1)
    }
}
