//
//  ConversationExport.swift
//  LocalMind
//
//  A conversation as Markdown, plain text or HTML (which the PDF export
//  prints). Each answer is labelled with the agent that gave it, as in the
//  chat; exports used to call every answer "LocalMind".
//

import Foundation

nonisolated enum ConversationExport {

    /// The messages worth exporting: what the user asked and what came back.
    /// System and tool turns are working state, never shown in the chat.
    static func visibleMessages(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.filter { $0.role == .user || $0.role == .assistant }
    }

    /// What Copy puts on the clipboard: the message as the chat shows it,
    /// without the note a stopped answer ends with.
    static func copiedText(of message: ChatMessage) -> String {
        visibleText(of: message.forModel)
    }

    /// An answer as Copy as Plain Text gives it: without Markdown or thinking.
    static func plainText(of message: ChatMessage) -> String {
        MarkdownPlainText.convert(
            copiedText(of: message).strippingThinkBlocks
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// A message as a Markdown quote, for replying to it: each line behind
    /// "> ", without thinking, attached files' text or a stopped answer's note.
    static func quote(of message: ChatMessage) -> String {
        let shown = ComposerAttachment.split(copiedText(of: message).strippingThinkBlocks).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return quote(shown)
    }

    static func quote(_ text: String) -> String {
        text
            .components(separatedBy: "\n")
            .map { $0.isEmpty ? ">" : "> " + $0 }
            .joined(separator: "\n")
    }

    /// What Find in Conversation looks for in a chat opened from a sidebar
    /// search: the whole search when the chat shows it, otherwise the first
    /// of its words that it shows. nil when only the title matched, or the
    /// words are only in text the chat doesn't show.
    static func findText(for query: String, in messages: [ChatMessage]) -> String? {
        let whole = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = visibleMessages(messages).map(visibleText(of:))
        let candidates = [whole] + whole.split(whereSeparator: \.isWhitespace).map(String.init)
        return candidates.first { candidate in
            !candidate.isEmpty && shown.contains { $0.localizedStandardContains(candidate) }
        }
    }

    /// "You", "LocalMind", or the agent that answered, e.g. "🔎 Researcher".
    static func speaker(for message: ChatMessage) -> String {
        guard message.role == .assistant else { return "You" }
        guard let name = message.agentName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return "LocalMind"
        }
        if let emoji = message.agentEmoji, !emoji.isEmpty { return "\(emoji) \(name)" }
        return name
    }

    /// The message as the chat shows it. Older chats kept an attached file's
    /// text in the message itself; that stays out, as it does in the chat.
    static func visibleText(of message: ChatMessage) -> String {
        guard message.attachedFileName != nil,
              let range = message.content.range(of: "\n\n📄 Attached file:") else {
            return message.content
        }
        return String(message.content[..<range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Somewhere Find in Conversation stops: a paragraph, list, table or
    /// other block of a message with the words.
    struct FindPlace: Hashable, Sendable {
        let messageID: UUID
        /// Counted within the message.
        let place: Int
    }

    /// Where the words appear, in the chat's order, ignoring case and
    /// accents. Only what the chat shows is searched: a hit in a hidden tool
    /// turn, or in an attached file's text an older chat kept in the message,
    /// used to count as a match with nothing to show.
    static func places(of query: String, in messages: [ChatMessage]) -> [FindPlace] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return visibleMessages(messages).flatMap { message -> [FindPlace] in
            let text = visibleText(of: message)
            guard text.localizedStandardContains(query) else { return [] }
            let blocks = MessageMarkdownView.places(in: MessageMarkdownView.cachedParse(text), holding: query)
            // Words that run over from one block to the next are in neither.
            return (0..<max(1, blocks.count)).map { FindPlace(messageID: message.id, place: $0) }
        }
    }

    static func markdown(title: String, messages: [ChatMessage], exportedAt: Date = Date()) -> String {
        var output = "# \(title)\n\n"
        output += "_Exported \(exportedAt.formatted(date: .abbreviated, time: .shortened))_\n\n---\n\n"
        for message in visibleMessages(messages) {
            output += "### \(speaker(for: message))\n\n"
            // Noted, not inlined: a picture's base64 would bury the text
            // (and Copy as Markdown would put megabytes on the clipboard).
            if let pictures = pictures(in: message) { output += "🖼️ \(pictures == 1 ? "Picture" : "\(pictures) pictures") attached\n\n" }
            if let file = message.attachedFileName { output += "📎 \(file)\n\n" }
            output += "\(visibleText(of: message))\n\n"
            let cited = citedSources(of: message).map { source -> String in
                let name = source.label
                    .replacingOccurrences(of: "[", with: "\\[")
                    .replacingOccurrences(of: "]", with: "\\]")
                return webLink(of: source).map { "[\(name)](<\($0)>)" } ?? name
            }
            if !cited.isEmpty { output += "Sources: \(cited.joined(separator: ", "))\n\n" }
        }
        return output
    }

    static func plainText(title: String, messages: [ChatMessage]) -> String {
        var output = "\(title)\n\(String(repeating: "=", count: title.count))\n\n"
        for message in visibleMessages(messages) {
            output += "[\(speaker(for: message).uppercased())]\n"
            if let pictures = pictures(in: message) { output += "Attached: \(pictures == 1 ? "a picture" : "\(pictures) pictures")\n" }
            if let file = message.attachedFileName { output += "Attached: \(file)\n" }
            // Answers without their Markdown, as they read on screen; what
            // you typed stays as you typed it.
            let text = visibleText(of: message)
            output += "\(message.role == .assistant ? MarkdownPlainText.convert(text) : text)\n"
            let cited = citedSources(of: message).map { source in
                webLink(of: source).map { "\(source.label) (\($0))" } ?? source.label
            }
            if !cited.isEmpty { output += "Sources: \(cited.joined(separator: ", "))\n" }
            output += "\n"
        }
        return output
    }

    /// What to call an answer saved on its own: its first heading, or else
    /// how it begins.
    static func title(ofAnswer text: String) -> String {
        let blocks = MessageMarkdownView.parse(text)
        for case .heading(_, let heading) in blocks { return MarkdownPlainText.convert(heading) }
        let words = MarkdownPlainText.convert(text).split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        return words.isEmpty ? "Answer" : words
    }

    /// The documents an answer drew on, each once, in the order cited — so
    /// an exported answer still says where it came from.
    static func citedSources(of message: ChatMessage) -> [CitedDocument] {
        guard message.role == .assistant, let sources = message.sources else { return [] }
        return CitedDocument.documents(in: sources, for: visibleText(of: message))
    }

    /// A web page source's address, when it's one a reader can open. A PDF's
    /// opens at the first page used, which browsers understand as "#page=12".
    static func webLink(of source: CitedDocument) -> String? {
        guard let address = source.webAddress, let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard let page = source.pages.first, page > 1, url.fragment == nil,
              DocumentPages.word(for: source.documentName) == "page" else { return address }
        return address + "#page=\(page)"
    }

    /// How many pictures the message has; nil for none.
    private static func pictures(in message: ChatMessage) -> Int? {
        let count = message.images.filter { !$0.isEmpty }.count
        return count == 0 ? nil : count
    }

    /// One message: its pictures, its text and what it cites.
    static func htmlContent(of message: ChatMessage) -> String {
        var content = ""
        for source in message.images.compactMap(imageDataURL) {
            content += "<p><img src=\"\(source)\" alt=\"\"></p>\n"
        }
        if let file = message.attachedFileName {
            content += "<p class=\"attachment\">📎 \(MarkdownHTML.escape(file))</p>\n"
        }
        content += MarkdownHTML.html(from: visibleText(of: message))
        // As in the chat: under the answer, what its tools returned.
        for source in (message.toolRuns ?? []).flatMap({ $0.pictures ?? [] }).compactMap(imageDataURL) {
            content += "<p><img src=\"\(source)\" alt=\"\"></p>\n"
        }
        let cited = citedSources(of: message).map { source -> String in
            let name = MarkdownHTML.escape(source.label)
            return webLink(of: source).map { "<a href=\"\(MarkdownHTML.escape($0))\">\(name)</a>" } ?? name
        }
        if !cited.isEmpty {
            content += "<p class=\"sources\">Sources: \(cited.joined(separator: ", "))</p>\n"
        }
        return content
    }

    /// The messages as HTML, one block each; the page around them is the
    /// caller's.
    static func htmlBody(messages: [ChatMessage]) -> String {
        var body = ""
        for message in visibleMessages(messages) {
            let role = message.role == .user ? "user" : "assistant"
            let content = htmlContent(of: message)
            body += """
            <div class="message \(role)">
              <div class="role">\(MarkdownHTML.escape(speaker(for: message)))</div>
              <div class="content">\(content)</div>
            </div>

            """
        }
        return body
    }

    /// The page around `htmlBody`, or around one answer without a title.
    static func htmlPage(title: String, body: String, showsTitle: Bool = true) -> String {
        let escapedTitle = MarkdownHTML.escape(title)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(escapedTitle)</title>
          <style>
            /* Force light, print-friendly styling regardless of the renderer's
               color scheme so exported PDFs are readable on paper. */
            :root { color-scheme: light; }
            body { font-family: -apple-system, system-ui, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 20px; background: #ffffff; color: #1d1d1f; line-height: 1.6; }
            h1 { font-weight: 600; color: #000; }
            .message { margin: 24px 0; page-break-inside: avoid; }
            .role { font-size: 13px; font-weight: 600; color: #6e6e73; margin-bottom: 4px; }
            .user .content { background: #f0f3f9; padding: 12px 16px; border-radius: 12px; color: #1d1d1f; }
            .assistant .content { padding: 4px 0; color: #1d1d1f; }
            .content p { margin: 0 0 10px; }
            .content > :last-child { margin-bottom: 0; }
            h2, h3, h4, h5, h6 { margin: 16px 0 8px; line-height: 1.3; }
            code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
            p code, .item code, td code, blockquote code { background: #f0f0f2; padding: 1px 4px; border-radius: 4px; }
            pre { background: #f5f5f7; padding: 12px 14px; border-radius: 8px; white-space: pre-wrap; word-wrap: break-word; margin: 0 0 10px; }
            .hl-k { color: #9b2393; }
            .hl-s { color: #c41a16; }
            .hl-c { color: #6e6e73; }
            .hl-n { color: #1c00cf; }
            .hl-a { color: #1a7f37; }
            .hl-r { color: #c41a16; }
            table { border-collapse: collapse; margin: 0 0 10px; }
            th, td { border: 1px solid #d2d2d7; padding: 6px 10px; vertical-align: top; }
            th { background: #f5f5f7; }
            blockquote { margin: 0 0 10px; padding-left: 12px; border-left: 3px solid #d2d2d7; color: #515154; }
            .list { margin: 0 0 10px; }
            .item { display: flex; gap: 6px; margin: 2px 0; }
            .marker { flex: none; min-width: 1em; color: #6e6e73; }
            hr { border: none; border-top: 1px solid #d2d2d7; margin: 12px 0; }
            img { max-width: 100%; max-height: 900px; }
            .user img { max-width: 320px; border-radius: 8px; }
            .attachment { font-size: 13px; color: #515154; }
            .sources { font-size: 12px; color: #6e6e73; }
            @media print {
              body { margin: 0; padding: 24px; }
              .message { page-break-inside: avoid; }
            }
          </style>
        </head>
        <body>
          \(showsTitle ? "<h1>\(escapedTitle)</h1>" : "")
          \(body)
        </body>
        </html>
        """
    }

    /// A file name for the export: no path separators or colons, no leading
    /// dot (a hidden file), not empty, and short enough to read in Finder.
    static func fileName(for title: String, maxLength: Int = 80) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters)
        var name = title.unicodeScalars
            .map { forbidden.contains($0) ? "-" : String($0) }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "_")
        while name.hasPrefix(".") || name.hasPrefix("-") || name.hasPrefix("_") { name.removeFirst() }
        if name.count > maxLength { name = String(name.prefix(maxLength)) }
        // The disk counts bytes, at most 255 with the extension and a number:
        // eighty emoji are far more, and the file couldn't be written.
        while name.utf8.count > 230 { name.removeLast() }
        return name.isEmpty ? "Conversation" : name
    }

    /// A file name for each title, ending in `ext`, none the same as another
    /// even on a disk that doesn't tell capitals from small letters:
    /// "Trip.md", "Trip 2.md", "trip 3.md".
    static func uniqueFileNames(for titles: [String], ext: String) -> [String] {
        var taken = Set<String>()
        return titles.map { title in
            let base = fileName(for: title)
            var candidate = "\(base).\(ext)"
            var number = 2
            while taken.contains(candidate.lowercased()) {
                candidate = "\(base) \(number).\(ext)"
                number += 1
            }
            taken.insert(candidate.lowercased())
            return candidate
        }
    }

    /// An attached picture inlined, so the export stands on its own.
    static func imageDataURL(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        // Labelled by its real type: a GIF, WebP or HEIC called JPEG doesn't
        // show in every viewer.
        return "data:\(ModelImage.mimeType(of: data));base64,\(data.base64EncodedString())"
    }
}
