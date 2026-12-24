import Foundation

/// A note of one's own, written by hand or with the model's help.
nonisolated struct Note: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var page: WritingPage
    var isPinned = false
    var profileID: UUID?
    var createdAt = Date()
    var updatedAt = Date()

    var title: String {
        let title = page.title
        return title == "New Page" ? "New Note" : title.replacingOccurrences(of: "**", with: "")
    }

    /// The start of what's under the title, for the list.
    var snippet: String {
        page.text.split(whereSeparator: \.isNewline).lazy
            .map { (line: Substring) -> String in
                // A table's cells, without its bars.
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                return cells.filter { !$0.isEmpty }.joined(separator: ", ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#*_>-+[]` \t"))
            }
            .filter { !$0.isEmpty }
            .dropFirst().first.map { String($0.prefix(120)) } ?? ""
    }

    /// Where a citation of it leads; also how its document is known.
    var address: String { Self.address(of: id) }

    static func address(of id: UUID) -> String { "localmind://note?id=\(id.uuidString)" }

    static func id(from address: String) -> UUID? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "localmind", url.host?.lowercased() == "note" else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
        return id.flatMap(UUID.init(uuidString:))
    }

    /// Those that have all the words of `search`, pinned ones first and then
    /// the latest changed.
    static func shown(_ notes: [Note], search: String) -> [Note] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return notes
            .filter { note in
                words.allSatisfy { note.page.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            .sorted { $0.isPinned != $1.isPinned ? $0.isPinned : $0.updatedAt > $1.updatedAt }
    }
}
