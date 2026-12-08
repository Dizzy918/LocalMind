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
