import Foundation

/// What the readers of models' replies have in common: cards, slides, to-dos
/// and the rest are asked for in one format and come in many.
nonisolated enum ReplyText {
    private static let link = try! NSRegularExpression(pattern: #"!?\[([^\]]+)\]\([^)\s]*\)"#)
    /// "*warm*", but not "2 * 3 * 4" or "snake_case".
    private static let emphasis = try! NSRegularExpression(pattern: #"(?<![*\w\\])\*(?![\s*])([^*\n]*[^*\s])\*(?![*\w])|(?<![_\w\\])_(?![\s_])([^_\n]*[^_\s])_(?![_\w])"#)

    /// Without Markdown's marks, where they'd be seen as they are.
    static func plain(_ text: String) -> String {
        var text = text
        for mark in ["**", "__", "`", "~~"] where text.components(separatedBy: mark).count > 2 {
            // The last of an odd number is a mark of its own.
            let parts = text.components(separatedBy: mark)
            text = parts.count.isMultiple(of: 2) ? parts.dropLast().joined() + mark + parts[parts.count - 1] : parts.joined()
        }
        text = replacing(emphasis, in: text, with: "$1$2")
        text = replacing(link, in: text, with: "$1")
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func replacing(_ pattern: NSRegularExpression, in text: String, with template: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// The cells of a table's row; nil for any other line, and none for the
    /// line under a table's head.
    static func cells(of line: String) -> [String]? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("|"), line.dropFirst().contains("|") else { return nil }
        var cells = line.dropFirst().replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } } ? [] : cells
    }
}
