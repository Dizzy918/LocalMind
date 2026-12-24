//
//  DocumentPages.swift
//  LocalMind
//
//  Which page of a PDF a passage is on. A source named the file and nothing
//  else, and finding the sentence in a contract of eighty pages was left to
//  the reader.
//

import Foundation

nonisolated enum DocumentPages {
    /// Between the pages of a text that has them; a form feed.
    static let mark = "\u{0C}"

    /// What a page of the document is called.
    static func word(for name: String) -> String {
        // From the web, a file is named "Talk.pptx — example.com".
        let file = name.components(separatedBy: " — ").first ?? name
        return ["pptx", "pptm", "ppsx", "ppsm", "ppt", "pps", "odp", "key"].contains((file as NSString).pathExtension.lowercased()) ? "slide" : "page"
    }

    /// `text` with "[Page 3]" where each starts, for a file attached to a
    /// message: asked what's on page 3, or which page something is on, the
    /// model had no way to tell.
    static func labelled(_ text: String, name: String) -> String {
        guard text.contains(mark) else { return text }
        let word = word(for: name).capitalized
        return text.components(separatedBy: mark).enumerated().compactMap { index, page in
            let written = page.trimmingCharacters(in: .whitespacesAndNewlines)
            return written.isEmpty ? nil : "[\(word) \(index + 1)]\n\(written)"
        }.joined(separator: "\n\n")
    }

    /// `text` without its marks, and where each page after the first starts,
    /// counted in UTF-16 as `NSString` does.
    static func taking(from text: String) -> (text: String, starts: [Int]) {
        guard text.contains(mark) else { return (text, []) }
        var plain = ""
        var starts: [Int] = []
        for (index, page) in text.components(separatedBy: mark).enumerated() {
            if index > 0 { starts.append(plain.utf16.count) }
            plain += page
        }
        return (plain, starts)
    }

    /// The page, from 1, that most of each passage is on. `passages` are what
    /// `EmbeddingService.chunk` made of `text`, in order. Nil for a text
    /// without pages.
    static func numbers(of passages: [String], in text: String, starts: [Int]) -> [Int]? {
        guard !starts.isEmpty else { return nil }
        let text = text.replacingOccurrences(of: "\r\n", with: "\n") as NSString
        var numbers: [Int] = []
        var position = 0
        var previous = ""
        var page = 1
        for passage in passages {
            // Without what's carried over from the passage before, each one
            // starts after the last one's end: a line that's on every page
            // isn't mistaken for the first of them.
            let own = KnowledgeBaseStore.ownContent(of: passage, after: previous)
            previous = passage
            let line = own.prefix { !$0.isNewline }.prefix(80)
            let found = text.range(of: String(line), options: .literal, range: NSRange(location: position, length: text.length - position))
            if found.location != NSNotFound {
                let length = min((own as NSString).length, text.length - found.location)
                let middle = found.location + length / 2
                page = (starts.firstIndex { $0 > middle } ?? starts.count) + 1
                position = found.location + length
            }
            numbers.append(page)
        }
        return numbers
    }

    /// Passages put back together with the marks of their pages, for a
    /// document that's rebuilt without its file.
    static func joining(_ passages: [(text: String, page: Int?)]) -> String {
        var result = ""
        var previous = ""
        var page = 1
        for (index, passage) in passages.enumerated() {
            if index > 0 { result += "\n\n" }
            if let next = passage.page, next > page {
                result += String(repeating: mark, count: next - page)
                page = next
            }
            result += index == 0 ? passage.text : KnowledgeBaseStore.ownContent(of: passage.text, after: previous)
            previous = passage.text
        }
        return result
    }

    /// Where `passage` is on a page, for marking it there: all of it, or the
    /// part of it that's on this page when it runs over from the one before
    /// or on to the next.
    ///
    /// Only letters and digits are compared. A passage has its broken words
    /// joined and its "ﬁ" spelled out, and its line breaks are others.
    static func range(of passage: String, onPage page: String) -> (range: NSRange, isWhole: Bool)? {
        let wanted = letters(of: passage).map(\.letter)
        let there = letters(of: page)
        guard wanted.count >= 12, there.count >= 12 else { return nil }
        let words = there.map(\.letter)
        func result(_ range: Range<Int>) -> NSRange {
            let start = there[range.lowerBound].place, last = there[range.upperBound - 1]
            return NSRange(location: start, length: last.place + last.length - start)
        }
        if let whole = firstRange(of: wanted[...], in: words) { return (result(whole), true) }
        // Its start at the end of the page, or its end at the start of one.
        // A few letters could be anything's.
        let most = min(wanted.count, words.count)
        guard most >= 24 else { return nil }
        for length in stride(from: most, through: 24, by: -1) {
            if words.suffix(length).elementsEqual(wanted.prefix(length)) {
                return (result(words.count - length..<words.count), false)
            }
            if words.prefix(length).elementsEqual(wanted.suffix(length)) {
                return (result(0..<length), false)
            }
        }
        return nil
    }

    private static func letters(of text: String) -> [(letter: Unicode.Scalar, place: Int, length: Int)] {
        var found: [(letter: Unicode.Scalar, place: Int, length: Int)] = []
        var place = 0
        for scalar in text.unicodeScalars {
            let length = scalar.utf16.count
            if CharacterSet.alphanumerics.contains(scalar) {
                for letter in PDFTextCleanup.spellingOutLigatures(in: String(scalar)).unicodeScalars {
                    found.append((letter, place, length))
                }
            }
            place += length
        }
        return found
    }

    private static func firstRange(of wanted: ArraySlice<Unicode.Scalar>, in words: [Unicode.Scalar]) -> Range<Int>? {
        guard let first = wanted.first, wanted.count <= words.count else { return nil }
        for start in 0...(words.count - wanted.count) where words[start] == first {
            if words[start..<start + wanted.count].elementsEqual(wanted) { return start..<start + wanted.count }
        }
        return nil
    }
}

/// A document an answer drew on, with everything that was used of it.
nonisolated struct CitedDocument: Identifiable {
    /// A passage and its number: the "[2]" a model writes means the second
    /// passage it was given.
    struct Passage: Identifiable {
        let number: Int
        let source: MessageSource
        var id: Int { number }
    }

    let documentName: String
    let webAddress: String?
    var passages: [Passage]

    private var documentID: UUID? { passages.first?.source.documentID }

    var id: Int { passages.first?.number ?? 0 }

    /// The pages used, each once, in order.
    var pages: [Int] { Set(passages.compactMap(\.source.page)).sorted() }

    /// ", p. 3, 12" or ", slide 4", or nothing for a document without pages.
    var pageNote: String {
        pages.isEmpty ? "" : (DocumentPages.word(for: documentName) == "page" ? ", p. " : ", slide ") + pages.map(String.init).joined(separator: ", ")
    }

    /// Whether the answer names passages by number, "[2]".
    var isNumbered = false

    var label: String { (isNumbered ? "[\(numbers)] " : "") + documentName + pageNote }

    var numbers: String { passages.map { String($0.number) }.joined(separator: ", ") }

    /// The documents of `sources`, each once, in the order they were found.
    /// `answer` is the text they're the sources of.
    static func documents(in sources: [MessageSource], for answer: String = "") -> [CitedDocument] {
        let isNumbered = !CitationLinks.numbers(in: answer, count: sources.count).isEmpty
        var documents: [CitedDocument] = []
        for (index, source) in sources.enumerated() {
            let passage = Passage(number: index + 1, source: source)
            if let known = documents.firstIndex(where: {
                $0.documentName == source.documentName && $0.webAddress == source.webAddress
                    // Two files can have one name. Together, "Open File" and
                    // "Show in PDF" opened the first for passages of both.
                    && ($0.documentID == source.documentID || $0.documentID == nil || source.documentID == nil)
            }) {
                documents[known].passages.append(passage)
            } else {
                documents.append(CitedDocument(
                    documentName: source.documentName, webAddress: source.webAddress, passages: [passage],
                    isNumbered: isNumbered
                ))
            }
        }
        return documents
    }
}
