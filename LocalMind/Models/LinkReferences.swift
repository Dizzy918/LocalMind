//
//  LinkReferences.swift
//  LocalMind
//
//  Links whose address is written further down: "[the docs][1]" in the text
//  and "[1]: https://example.com" at the end, as models that cite their
//  sources often write. Each paragraph is formatted by itself, so the address
//  was never found: the brackets were shown as typed and nothing opened.
//

import Foundation

nonisolated enum LinkReferences {
    /// `segments` with those links written out where they're used, and the
    /// lines that only gave their address left out. An address nothing in
    /// the text refers to stays, as a list of sources does.
    static func resolved(_ segments: [MarkdownFence.Segment]) -> [MarkdownFence.Segment] {
        var addresses: [String: String] = [:]
        for case .prose(let lines) in segments {
            for line in lines {
                guard let (label, address) = definition(in: line), addresses[label] == nil else { continue }
                addresses[label] = address
            }
        }
        guard !addresses.isEmpty else { return segments }

        var used: Set<String> = []
        let linked = segments.map { segment -> MarkdownFence.Segment in
            guard case .prose(let lines) = segment else { return segment }
            return .prose(lines.map { definition(in: $0) == nil ? linking($0, to: addresses, used: &used) : $0 })
        }
        return linked.compactMap { segment in
            guard case .prose(let lines) = segment else { return segment }
            let kept = lines.filter { line in definition(in: line).map { !used.contains($0.label) } ?? true }
            return kept.isEmpty ? nil : .prose(kept)
        }
    }

    /// "[label]: address", with or without a title after it. Web and mail
    /// addresses only: no other link opens.
    static func definition(in line: String) -> (label: String, address: String)? {
        guard line.contains("]:"),
              let match = definitionPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let label = Range(match.range(at: 1), in: line),
              let address = Range(match.range(at: 2), in: line) else { return nil }
        // Brackets in it would end the link early.
        let encoded = line[address].replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return (normalized(String(line[label])), encoded)
    }

    private static let definitionPattern = try! NSRegularExpression(
        pattern: #"^ {0,3}\[([^\[\]]{1,200})\]:[ \t]*<?((?:https?://|mailto:)[^\s<>]+)>?(?:[ \t]+(?:"[^"]*"|'[^']*'|\([^)]*\)))?[ \t]*$"#,
        options: .caseInsensitive
    )

    /// Code and links that have their address come first, so that nothing
    /// inside one is taken for a reference.
    private static let usePattern = try! NSRegularExpression(
        pattern: #"`+[^`]*`+|\[[^\[\]]*\]\([^)]*\)|(?<!\\)\[([^\[\]]+)\](?:\[([^\[\]]*)\])?(?![(:])"#
    )

    private static func linking(_ line: String, to addresses: [String: String], used: inout Set<String>) -> String {
        guard line.contains("[") else { return line }
        let text = line as NSString
        var result = ""
        var cursor = 0
        for match in usePattern.matches(in: line, range: NSRange(location: 0, length: text.length)) {
            guard match.range(at: 1).location != NSNotFound else { continue }
            let words = text.substring(with: match.range(at: 1))
            let named = match.range(at: 2).location == NSNotFound ? "" : text.substring(with: match.range(at: 2))
            let label = normalized(named.isEmpty ? words : named)
            guard let address = addresses[label] else { continue }
            used.insert(label)
            result += text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            // A bare "[1]" or "[^1]" is a citation, and keeps its brackets:
            // "supports tabs1" reads as a slip.
            let number = words.hasPrefix("^") ? String(words.dropFirst()) : words
            let isCitation = named.isEmpty && (words.hasPrefix("^") || Int(words) != nil)
            result += isCitation ? "\\[[\(number)](\(address))\\]" : "[\(words)](\(address))"
            cursor = match.range.location + match.range.length
        }
        guard cursor > 0 else { return line }
        return result + text.substring(from: cursor)
    }

    /// Labels match whatever their case and spacing.
    private static func normalized(_ label: String) -> String {
        label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
