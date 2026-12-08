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

    /// One already cut to size: a sent message's attachment, taken back.
    private init(name: String, sentText: String) {
        self.name = name
        text = sentText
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

    /// A sent message taken apart again, the reverse of `message`, so a
    /// recalled prompt's files come back as chips rather than as pages of
    /// fenced text. A message that doesn't end in attachments is all text.
    static func split(_ content: String) -> (text: String, attachments: [ComposerAttachment]) {
        let lines = content.components(separatedBy: "\n")
        for start in lines.indices where start == 0 || lines[start - 1].isEmpty {
            guard let attachments = attachments(in: lines[start...]) else { continue }
            let typed = start == 0 ? "" : lines[..<(start - 1)].joined(separator: "\n")
            return (typed, attachments)
        }
        return (content, [])
    }

    /// The attachments `lines` consist of, one after another with a blank
    /// line between; nil if anything else is there.
    private static func attachments(in lines: ArraySlice<String>) -> [ComposerAttachment]? {
        var found: [ComposerAttachment] = []
        var index = lines.startIndex
        while index < lines.endIndex {
            guard let name = MessageMarkdownView.attachmentName(in: lines[index]),
                  lines[index].hasPrefix("📄 "),
                  index + 1 < lines.endIndex else { return nil }
            let fence = lines[index + 1]
            guard fence.count >= 3, fence.allSatisfy({ $0 == "`" }),
                  let close = lines[(index + 2)...].firstIndex(of: fence) else { return nil }
            found.append(ComposerAttachment(name: name, sentText: lines[(index + 2)..<close].joined(separator: "\n")))
            index = close + 1
            if index < lines.endIndex {
                guard lines[index].isEmpty, index + 1 < lines.endIndex else { return nil }
                index += 1
            }
        }
        return found.isEmpty ? nil : found
    }
}
