//
//  FeedText.swift
//  LocalMind
//
//  What's new in an RSS or Atom feed, as text.
//

import Foundation

/// A site's feed, read as its newest entries: headline, date, address and
/// the first lines. A feed was refused as "application/rss+xml", or read as
/// raw XML when the site called it plain xml.
nonisolated enum FeedText {
    /// Enough for a morning's news, and little enough for a small model to
    /// read all of.
    static let entryLimit = 25
    static let summaryLimit = 400

    static func isFeed(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        return ["<rss", "<feed", "<rdf:RDF"].contains { tag in
            guard let range = head.range(of: tag) else { return false }
            // "<feed>" or "<feed xmlns=…", not "<feedback>".
            return head[range.upperBound...].first.map { $0.isWhitespace || $0 == ">" } ?? false
        }
    }

    /// The feed's title and its entries; nil when it isn't one, or is empty.
    static func read(_ data: Data) -> (title: String?, text: String)? {
        guard isFeed(data) else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        // One cut off or broken further down still has its first entries.
        _ = parser.parse()
        let entries = reader.entries.prefix(entryLimit).compactMap(described)
        guard !entries.isEmpty else { return nil }
        return (plain(reader.title), entries.joined(separator: "\n\n"))
    }

    private static func described(_ entry: Entry) -> String? {
        let title = plain(entry.title)
        var summary = plain(entry.summary) ?? plain(entry.content)
        if let long = summary, long.count > summaryLimit {
            let cut = long.prefix(summaryLimit)
            summary = (cut.lastIndex(where: \.isWhitespace).map { String(cut[..<$0]) } ?? String(cut)) + "…"
        }
        // Many repeat the headline as the summary.
        if summary == title { summary = nil }
        guard title != nil || summary != nil else { return nil }
        let date = onOneLine(entry.date) ?? onOneLine(entry.updated)
        return [title, date, onOneLine(entry.link).map(withoutTracking), summary].compactMap(\.self).joined(separator: "\n")
    }

    /// "?utm_source=rss&…" says where a click came from. It's no part of the
    /// address, and for 25 entries it's a good deal to read.
    private static func withoutTracking(_ link: String) -> String {
        guard var parts = URLComponents(string: link), let items = parts.percentEncodedQueryItems else { return link }
        let kept = items.filter { !$0.name.hasPrefix("utm_") && !$0.name.hasPrefix("at_") }
        guard kept.count < items.count else { return link }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.string ?? link
    }

    /// Entries carry HTML, escaped or not.
    private static func plain(_ text: String) -> String? {
        onOneLine(text.contains("<") || text.contains("&") ? WebPageImporter.readableText(ofBody: text) ?? "" : text)
    }

    private static func onOneLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    private struct Entry {
        var title = "", date = "", updated = "", link = "", summary = "", content = ""
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var title = ""
        var entries: [Entry] = []
        private var entry: Entry?
        /// The elements open around what's being read.
        private var open: [String] = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            if name == "item" || name == "entry" { entry = Entry() }
            open.append(name)
            // Atom has the address as an attribute, among others: the
            // comments, an enclosure, the feed itself.
            if name == "link", let address = attributes["href"], entry?.link.isEmpty == true,
               attributes["rel"] ?? "alternate" == "alternate" {
                entry?.link = address
            }
            // Words of an entry written as XHTML don't run together.
            if let start = entryStart, open.count > start + 2 { add(" ") }
        }

        func parser(
            _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
        ) {
            open.removeLast()
            guard name == "item" || name == "entry", let done = entry else { return }
            entries.append(done)
            entry = nil
            if entries.count >= FeedText.entryLimit { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { add(string) }

        func parser(_ parser: XMLParser, foundCDATA block: Data) { add(String(decoding: block, as: UTF8.self)) }

        private var entryStart: Int? { open.lastIndex { $0 == "item" || $0 == "entry" } }

        private func add(_ text: String) {
            guard entry != nil else {
                // The channel's own title, not its picture's.
                if open.last == "title", let parent = open.dropLast().last, parent == "channel" || parent == "feed" { title += text }
                return
            }
            guard let start = entryStart, start + 1 < open.count else { return }
            switch open[start + 1] {
            case "title": entry?.title += text
            case "link": entry?.link += text
            case "description", "summary": entry?.summary += text
            case "content", "content:encoded": entry?.content += text
            case "pubDate", "published", "dc:date": entry?.date += text
            case "updated": entry?.updated += text
            default: break
            }
        }
    }
}
