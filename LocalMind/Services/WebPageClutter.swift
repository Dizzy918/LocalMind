//
//  WebPageClutter.swift
//  LocalMind
//
//  What stands around a web page's text without being part of it: menus,
//  share buttons, "related stories", cookie notices, adverts and what the
//  page itself hides. Newer sites mark these up as <nav> and <aside>, but
//  most name them only in a class, and they came into the knowledge base
//  with the article, sometimes ten times its length.
//

import Foundation

nonisolated enum WebPageClutter {
    /// `html` without those parts. Comments stay: on a forum they're what
    /// the page is for.
    static func removed(from html: String) -> String {
        let source = html as NSString
        let tags = tagPattern.matches(in: html, range: NSRange(location: 0, length: source.length))
        let prose = Tally(proseRuns(in: html))
        let words = Tally(unlinkedRuns(between: tags, in: source))
        let ends = ends(of: tags, in: source)
        var result = ""
        var kept = 0
        var index = 0
        while index < tags.count {
            let tag = tags[index]
            index += 1
            guard tag.range.location >= kept else { continue }
            let attributes = source.substring(with: tag.range(at: 3))
            let name = source.substring(with: tag.range(at: 2)).lowercased()
            if tag.range(at: 1).length == 0, containers.contains(name), case let limit = mostHeld(byOneWith: attributes), limit > 0,
               let end = ends[index - 1] {
                let range = NSRange(location: tag.range.location, length: end - tag.range.location)
                // A name can mislead ("has-sidebar" around everything), so
                // what holds much of the page's text is kept regardless.
                // So is most of the page hidden until a script shows it.
                // Words outside links count too: a restaurant's "menu" is
                // the page, and has no paragraphs.
                let held = max(prose.share(in: range), words.share(in: range))
                // Wikipedia hides its formulas' text behind pictures of them.
                if held < limit, source.range(of: "<math", range: range).location == NSNotFound {
                    result += source.substring(with: NSRange(location: kept, length: range.location - kept)) + " "
                    kept = end
                    continue
                }
            }
            // A ">" inside an attribute ended the tag there, and the rest of
            // it, often a page of data for a script, was read as text.
            if attributes.contains(">") {
                result += source.substring(with: NSRange(location: kept, length: tag.range.location - kept))
                result += source.substring(with: tag.range).dropLast().replacingOccurrences(of: ">", with: "&gt;") + ">"
                kept = tag.range.location + tag.range.length
            }
        }
        return result + source.substring(from: kept)
    }

    /// How much running text `html` has: whole sentences in paragraphs, not
    /// links and labels.
    static func proseLength(in html: String) -> Int {
        proseRuns(in: html).reduce(0) { $0 + $1.length }
    }

    // MARK: - Tags

    /// A tag: its slash, name and attributes. An attribute's value may hold
    /// anything but its own quote.
    private static let tagPattern = try! NSRegularExpression(
        pattern: #"<(/?)([a-zA-Z][a-zA-Z0-9:-]*)((?:[^<>"'=]++|=\s*+(?:"[^"]*+"|'[^']*+')?+|["'])*+)>"#
    )

    /// The elements a site puts such parts in.
    private static let containers: Set<String> = ["div", "section", "ul", "ol", "dl", "form", "span", "p", "table", "header"]

    /// Where each container ends, by the number of the tag that opens it.
    /// Ones that are never closed aren't there.
    private static func ends(of tags: [NSTextCheckingResult], in source: NSString) -> [Int: Int] {
        var open: [String: [Int]] = [:]
        var ends: [Int: Int] = [:]
        for (index, tag) in tags.enumerated() {
            let name = source.substring(with: tag.range(at: 2)).lowercased()
            guard containers.contains(name) else { continue }
            if tag.range(at: 1).length == 0 {
                open[name, default: []].append(index)
            } else if let opened = open[name]?.popLast() {
                ends[opened] = tag.range.location + tag.range.length
            }
        }
        return ends
    }

    // MARK: - Names

    private static let attributePattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w-])(class|id|role|style|hidden)(?![\w-])(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#
    )

    private static let roles: Set<String> = [
        "navigation", "complementary", "contentinfo", "search", "dialog", "alertdialog", "menu", "menubar", "toolbar",
    ]

    private static let names: Set<String> = [
        "sidebar", "breadcrumb", "breadcrumbs", "related", "footer", "menu", "navbar", "nav", "navigation", "navbox",
        "social", "share", "sharing", "sharebar", "sponsor", "sponsored", "sponsors", "promo", "promos", "promoted",
        "newsletter", "cookie", "cookies", "gdpr", "consent", "popup", "modal", "pagination", "pager",
        "outbrain", "taboola", "zergnet", "ad", "ads", "advert", "advertisement", "advertising", "adsense",
        "recommended", "recommendations", "recirculation", "editsection", "noprint", "skiplink", "masthead",
    ]

    /// Said of what holds the text itself.
    private static let contentNames: Set<String> = ["article", "body", "content", "main", "column", "post", "entry", "text"]

    /// How much of the page's text, in tenths, an element with these
    /// attributes may hold and still be left out; 0 for one that isn't
    /// marked as anything to leave out.
    static func mostHeld(byOneWith attributes: String) -> Int {
        guard !attributes.isEmpty else { return 0 }
        let source = attributes as NSString
        for match in attributePattern.matches(in: attributes, range: NSRange(location: 0, length: source.length)) {
            let value = (2...4).map { match.range(at: $0) }.first { $0.location != NSNotFound }.map { source.substring(with: $0) } ?? ""
            switch source.substring(with: match.range(at: 1)).lowercased() {
            case "hidden":
                if value.lowercased() != "until-found" { return 6 }
            case "role":
                if roles.contains(value.lowercased()) { return 3 }
            case "style":
                if value.range(of: #"(?i)(display\s*:\s*none|visibility\s*:\s*hidden)"#, options: .regularExpression) != nil { return 6 }
            default:
                // One name at a time: "article-footer" is a footer, while
                // "content-with-sidebar" isn't one.
                for name in value.split(whereSeparator: \.isWhitespace) {
                    let words = words(in: name)
                    if let last = words.last, names.contains(last), !words.contains(where: { ["has", "no", "with", "without"].contains($0) }) {
                        return 3
                    }
                    if words.contains(where: names.contains), !words.contains(where: { contentNames.contains($0) || ["has", "no", "with", "without"].contains($0) }) {
                        return 3
                    }
                }
            }
        }
        return 0
    }

    /// "relatedStories" and "related-stories" as their words. Letters right
    /// after a digit aren't one: "e1ad" is a number made up for the page.
    private static func words(in name: Substring) -> [String] {
        var words: [String] = []
        var word = ""
        var afterSmall = false
        var afterDigit = false
        for character in name {
            guard character.isLetter else {
                if !word.isEmpty { words.append(word) }
                word = ""
                afterSmall = false
                afterDigit = character.isNumber
                continue
            }
            if afterDigit { continue }
            if character.isUppercase, afterSmall {
                words.append(word)
                word = ""
            }
            afterSmall = character.isLowercase
            word += character.lowercased()
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    // MARK: - Prose

    private typealias Run = (location: Int, length: Int)

    /// Runs added up from the start, so that a part's share takes no going
    /// through all of them.
    private nonisolated struct Tally {
        private let locations: [Int]
        private let sums: [Int]

        init(_ runs: [Run]) {
            locations = runs.map(\.location)
            sums = runs.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.length) }
        }

        /// How much of the text starts in `range`, in tenths.
        func share(in range: NSRange) -> Int {
            guard let total = sums.last, total > 0 else { return 0 }
            return (sums[first(from: range.location + range.length)] - sums[first(from: range.location)]) * 10 / total
        }

        private func first(from location: Int) -> Int {
            var low = 0, high = locations.count
            while low < high {
                let middle = (low + high) / 2
                if locations[middle] < location { low = middle + 1 } else { high = middle }
            }
            return low
        }
    }

    /// The text between tags that isn't a link's.
    private static func unlinkedRuns(between tags: [NSTextCheckingResult], in source: NSString) -> [Run] {
        var runs: [Run] = []
        var isLink = false
        for (index, tag) in tags.enumerated() {
            if tag.range(at: 2).length == 1, source.compare("a", options: .caseInsensitive, range: tag.range(at: 2)) == .orderedSame {
                isLink = tag.range(at: 1).length == 0
            }
            let start = tag.range.location + tag.range.length
            let end = index + 1 < tags.count ? tags[index + 1].range.location : source.length
            guard !isLink, end > start else { continue }
            let text = source.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { runs.append((start, text.utf16.count)) }
        }
        return runs
    }

    private static let paragraphPattern = try! NSRegularExpression(pattern: #"(?is)<p\b[^>]*>(.*?)(?=</p\s*>|<p\b|</div\s*>)"#)

    /// Where each paragraph of 80 characters or more starts, and its length.
    private static func proseRuns(in html: String) -> [Run] {
        let source = html as NSString
        return paragraphPattern.matches(in: html, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard match.range(at: 1).length >= 80 else { return nil }
            let words = source.substring(with: match.range(at: 1))
                .replacingOccurrences(of: #"(?is)<a\b[^>]*>.*?</a\s*>|<[^>]+>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return words.count >= 80 ? (match.range.location, words.count) : nil
        }
    }
}
