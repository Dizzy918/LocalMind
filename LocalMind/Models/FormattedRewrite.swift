//
//  FormattedRewrite.swift
//  LocalMind
//
//  Puts a corrected text into the formatting of the one it replaces. The
//  model reads and writes plain text, so an email corrected in place lost its
//  bold words, its links and its pictures over one misspelt word.
//

import AppKit

nonisolated enum FormattedRewrite {
    /// Stands for a picture or a file in formatted text.
    private static let attachment = "\u{FFFC}"

    /// Whether `text` looks the same all through, and has no pictures: then
    /// plain text will do, which takes on the look of where it goes.
    static func isPlain(_ text: NSAttributedString) -> Bool {
        guard text.length > 0 else { return true }
        var range = NSRange()
        _ = text.attributes(at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length))
        return range.length == text.length && !text.string.contains(attachment)
    }

    /// What the model reads of it.
    static func words(of text: NSAttributedString) -> String {
        text.string.replacingOccurrences(of: attachment, with: "")
    }

    /// `original` with its words changed to those of `new`. What stays keeps
    /// its formatting, a changed word takes that of the one before it, and
    /// pictures are never taken out.
    static func applying(_ new: String, to original: NSAttributedString) -> NSAttributedString {
        let old = tokens(of: original.string), wanted = tokens(of: new)
        var isRemoved = Array(repeating: false, count: old.count)
        var isInserted = Array(repeating: false, count: wanted.count)
        for change in wanted.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): isRemoved[offset] = true
            case .insert(let offset, _, _): isInserted[offset] = true
            }
        }
        var starts: [Int] = []
        var length = 0
        for token in old {
            starts.append(length)
            length += token.utf16.count
        }

        let result = NSMutableAttributedString()
        func keep(_ index: Int) {
            result.append(original.attributedSubstring(from: NSRange(location: starts[index], length: old[index].utf16.count)))
        }
        func look(at index: Int) -> [NSAttributedString.Key: Any] {
            guard original.length > 0 else { return [:] }
            var look = original.attributes(at: min(starts[index], original.length - 1), effectiveRange: nil)
            look[.attachment] = nil
            return look
        }

        var i = 0, j = 0
        while i < old.count || j < wanted.count {
            var removed: [Int] = []
            while i < old.count, isRemoved[i] {
                if old[i] == attachment { keep(i) } else { removed.append(i) }
                i += 1
            }
            var inserted: [Int] = []
            while j < wanted.count, isInserted[j] {
                inserted.append(j)
                j += 1
            }
            for (place, index) in inserted.enumerated() {
                let model: [NSAttributedString.Key: Any]
                if !removed.isEmpty {
                    model = look(at: removed[min(place, removed.count - 1)])
                } else if i > 0 {
                    // Beside a link, not part of it.
                    var before = look(at: i - 1)
                    if i >= old.count || look(at: i)[.link] == nil { before[.link] = nil }
                    model = before
                } else {
                    model = old.isEmpty ? [:] : look(at: 0)
                }
                result.append(NSAttributedString(string: wanted[index], attributes: model))
            }
            // The next word both have.
            if i < old.count, j < wanted.count, !isRemoved[i], !isInserted[j] {
                keep(i)
                i += 1
                j += 1
            }
        }
        return result
    }

    /// Words, and every other character by itself.
    static func tokens(of text: String) -> [String] {
        var tokens: [String] = []
        var word = ""
        for character in text {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                if !word.isEmpty { tokens.append(word) }
                word = ""
                tokens.append(String(character))
            }
        }
        if !word.isEmpty { tokens.append(word) }
        return tokens
    }
}

extension FormattedRewrite {
    /// The formatted text on `pasteboard`; nil when it has none, or none
    /// worth keeping.
    static func selected(on pasteboard: NSPasteboard) -> NSAttributedString? {
        let text = pasteboard.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) }
            ?? pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        guard let text, !isPlain(text) else { return nil }
        return text
    }

    static func write(_ text: NSAttributedString, to pasteboard: NSPasteboard) {
        let all = NSRange(location: 0, length: text.length)
        if text.string.contains(attachment), let data = text.rtfd(from: all) {
            pasteboard.setData(data, forType: .rtfd)
        }
        if let data = text.rtf(from: all) { pasteboard.setData(data, forType: .rtf) }
    }
}
