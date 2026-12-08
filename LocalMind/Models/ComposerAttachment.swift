//
//  ComposerAttachment.swift
//  LocalMind
//
//  A file's text waiting in the message box. It used to be pasted into the
//  box itself, so dropping a PDF buried what you were typing under pages of
//  its text; now it waits as a chip and is sent after the typed message, in
//  the "📄 name:" form a message shows folded.
//

import Foundation

nonisolated struct ComposerAttachment: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    let name: String
    let text: String

    /// Longest text attached to one message. A whole book would swamp any
    /// model's context; the knowledge base is the place for those.
    static let characterLimit = 100_000

    init(name: String, fullText: String) {
        self.name = name
        if fullText.count > Self.characterLimit {
            text = String(fullText.prefix(Self.characterLimit))
                + "\n[… \(fullText.count - Self.characterLimit) more characters not included]"
        } else {
            text = fullText
        }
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

    /// What's sent: the typed text, then each attachment.
    static func message(text: String, attachments: [ComposerAttachment]) -> String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([typed].filter { !$0.isEmpty } + attachments.map(\.messageText))
            .joined(separator: "\n\n")
    }
}
