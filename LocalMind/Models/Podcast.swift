import Foundation

/// A conversation between two voices about a subject or a document. The
/// sound is made from the lines and can be made again, so only they are kept.
nonisolated struct Podcast: Codable, Identifiable, Equatable, Sendable {
    struct Line: Codable, Equatable, Sendable {
        /// 0 asks, 1 knows.
        var speaker: Int
        var text: String
    }

    var id = UUID()
    var title: String
    var lines: [Line]
    var profileID: UUID?
    var createdAt = Date()

    /// To read, or to paste somewhere.
    var transcript: String {
        lines.map { "\($0.speaker == 0 ? "A" : "B"): \($0.text)" }.joined(separator: "\n\n")
    }

    /// The line being said at `time`, of lines that begin at `starts`.
    static func line(at time: Double, starts: [Double]) -> Int? {
        starts.lastIndex { $0 <= time + 0.05 }
    }

    static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + "\(whole % 60)"
    }
}

nonisolated enum PodcastWriting {
    static let instructions = "You write the words of a podcast. Reply with what the two hosts say, in the format asked for, and nothing else."

    /// In minutes, and about how many lines that is.
    static let lengths: [(minutes: Int, lines: Int)] = [(2, 14), (5, 34), (8, 54)]

    static func prompt(topic: String, text: String?, lines: Int, language: String? = nil) -> String {
        let subject = text.map { "on this text. Say only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n"
        return """
        Write a conversation between two podcast hosts, A and B, \(subject)
        - About \(lines) lines in all, one to four sentences each, A and B in turns
        - A asks what a curious listener would ask, B knows the subject and explains it with examples
        - The way people talk: short sentences, a reaction here and there. No lists, headings, emoji or stage directions
        - Begin with what it is about and why that matters, and end with the one thing to remember
        - The hosts have no names, and there is no show to welcome anyone to
        - \(WritingLanguage.rule(language, of: text == nil ? "the subject" : "the text", isAsked: text == nil))

        Format:
        A: What A says
        B: What B says
        """
    }

    /// "A:", "**Host A (laughing):**" or "[Anne-Marie]:".
    private static let label = try! NSRegularExpression(pattern: #"^[\s*_#>\[-]*(\p{L}[\p{L}\d .'’-]{0,24}?|[12])\s*\]?\s*[*_]*\s*(?:[(\[][^)\]]{1,40}[)\]])?\s*[*_]*\s*[:\uFF1A]\s*[*_]*\s*(.*)$"#)
    /// Where the other one begins on the same line.
    private static let change = try! NSRegularExpression(pattern: #"(?<=[.!?…"”)*])\s+(?=[*_]{0,3}(?:(?:Host|Speaker) ?[12]|(?:(?:Host|Speaker) )?[AB])[*_]{0,3}:)"#)
    private static let direction = try! NSRegularExpression(
        pattern: #"\s*(?:\[[^\]\n]{1,60}\]|\*\([^)\n]{1,60}\)\*|\((?:[^)\n]{0,30}\b)?(?:laugh|chuckl|paus|music|sigh|smil|intro|outro)[^)\n]{0,30}\))"#, options: .caseInsensitive)

    /// The lines in a reply. Models call the hosts what they like; the first
    /// two who speak more than once are taken for them.
    static func read(_ reply: String) -> [Podcast.Line] {
        var spoken: [(name: String, text: String)] = []
        var isAfterRule = false
        let reply = ReplyText.replacing(change, in: reply.strippingThinkBlocks, with: "\n")
        for line in reply.components(separatedBy: .newlines) {
            let whole = NSRange(line.startIndex..., in: line)
            if let match = label.firstMatch(in: line, range: whole),
               let name = Range(match.range(at: 1), in: line), let text = Range(match.range(at: 2), in: line) {
                spoken.append((line[name].trimmingCharacters(in: .whitespaces), String(line[text])))
                isAfterRule = false
            } else if line.allSatisfy({ $0.isWhitespace || "-*_=#`".contains($0) }) {
                if !line.allSatisfy(\.isWhitespace) { isAfterRule = true }
            } else if !spoken.isEmpty, !isAfterRule {
                // Not "End of episode", under a line of its own.
                spoken[spoken.count - 1].text += " " + line
            }
        }
        let counts = Dictionary(spoken.map { ($0.name.lowercased(), 1) }, uniquingKeysWith: +)
        var hosts: [String] = []
        for name in spoken.map({ $0.name.lowercased() }) where !hosts.contains(name) && (counts[name] ?? 0) > 1 { hosts.append(name) }
        // Two lines are a very short one.
        if hosts.count < 2 { hosts = spoken.map { $0.name.lowercased() }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        hosts = Array(hosts.prefix(2))
        // "B:" first is still B, who knows.
        if hosts.count == 2, ["b", "2", "host b", "host 2", "speaker b", "speaker 2"].contains(hosts[0]) { hosts.reverse() }
        guard hosts.count == 2 else { return [] }

        var lines: [Podcast.Line] = []
        for (name, text) in spoken {
            let words = clean(text)
            guard !words.isEmpty else { continue }
            if let speaker = hosts.firstIndex(of: name.lowercased()) {
                lines.append(Podcast.Line(speaker: speaker, text: words))
            } else if !lines.isEmpty {
                // "Remember this: …" on a line of its own is still theirs.
                lines[lines.count - 1].text += " " + name.prefix(1).uppercased() + name.dropFirst() + ": " + words
            }
        }
        return lines
    }

    private static func clean(_ text: String) -> String {
        let whole = NSRange(text.startIndex..., in: text)
        return direction.stringByReplacingMatches(in: text, range: whole, withTemplate: "")
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
