//
//  PageAddresses.swift
//  LocalMind
//
//  Web addresses typed into a message.
//

import Foundation

/// The pages a message names. A model sees only their addresses: asked to
/// "summarize https://…" it made up what the page might say.
nonisolated enum PageAddresses {
    /// The most offered for one message.
    static let limit = 3

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Pages in what's being written that LocalMind could read. "README.md"
    /// and "example.com" on their own are more often names than pages, code
    /// and this Mac's own servers are being talked about rather than read,
    /// and a picture or a film has no text.
    static func find(in text: String) -> [URL] {
        guard text.localizedCaseInsensitiveContains("://") || text.localizedCaseInsensitiveContains("www."),
              let detector else { return [] }
        // Every other part between ``` marks is code.
        let prose = text.components(separatedBy: "```").enumerated()
            .filter { $0.offset.isMultiple(of: 2) }.map(\.element).joined(separator: "\n")
        var found: [URL] = []
        for match in detector.matches(in: prose, range: NSRange(prose.startIndex..., in: prose)) {
            guard found.count < limit else { break }
            guard let range = Range(match.range, in: prose) else { continue }
            let written = prose[range].lowercased()
            guard written.hasPrefix("http://") || written.hasPrefix("https://") || written.hasPrefix("www.") else { continue }
            // The detector makes "www.example.com" plain http.
            guard let url = written.hasPrefix("www.")
                    ? WebPageImporter.webAddress(from: String(prose[range])) : match.url,
                  let host = url.host, host.contains("."), !WebPageImporter.isOnLocalNetwork(host),
                  !unreadable.contains(url.pathExtension.lowercased()), !found.contains(url) else { continue }
            found.append(url)
        }
        return found
    }

    private static let unreadable: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "mp4", "mov", "webm", "mp3", "m4a", "wav", "zip", "dmg", "git"
    ]

    /// How a page is named where it's offered: "example.com/news/today".
    static func name(of url: URL) -> String {
        var name = url.host ?? url.absoluteString
        if name.hasPrefix("www.") { name.removeFirst(4) }
        return url.path.isEmpty || url.path == "/" ? name : name + url.path
    }

    /// `text` for a title, with its addresses as they'd be said: "News on
    /// bbc.com/sport" rather than "News on https://www.bbc.com/sp...".
    static func shortening(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"https?://(?:www\.)?([^\s/]+(?:/[^\s?#]*[^\s?#/.,;:!)])?)/?(?:[?#][^\s]*[^\s.,;:!?)])?"#,
            with: "$1", options: [.regularExpression, .caseInsensitive]
        )
    }

    /// Goes with a question that names pages nobody read, for a model with
    /// no tools to read them. Nil when there's nothing to say; a message
    /// with something attached may well have the page.
    static func note(for message: String) -> String? {
        let parts = ComposerAttachment.split(message)
        guard parts.attachments.isEmpty, !find(in: parts.text).isEmpty else { return nil }
        return """


            (You were given only the web address, not the page, and can't open it. If the answer depends on what the page \
            says, say that you haven't read it instead of guessing from the address.)
            """
    }
}
