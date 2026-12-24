import Foundation

/// Which of a chat's messages are laid out.
///
/// A `LazyVStack` only guesses the heights of what it hasn't drawn. With a
/// one-line question after an answer of several screens the guesses could go
/// back and forth for ever, and the app froze. So the messages drawn are
/// all laid out for real, and a long chat has more of them added as the
/// reader comes near either end.
nonisolated struct ChatPart: Equatable {
    /// As many as fill the window and some more.
    static let page = 16

    /// nil is a page before the end, as a chat opens.
    private(set) var first: Int?
    /// nil is the chat's end, wherever that comes to be.
    private(set) var end: Int?

    func range(in count: Int) -> Range<Int> {
        let end = min(end ?? count, count)
        let page = max(0, end - Self.page)
        // Fewer messages than there were: some of them were deleted.
        return min(first ?? page, page)..<end
    }

    func hasEarlier(in count: Int) -> Bool { range(in: count).lowerBound > 0 }
    var hasLater: Bool { end != nil }

    /// The newest ones. Those still laid out from before stay, unless they
    /// have become many.
    mutating func goToLatest(of count: Int) {
        let stays = end == nil && first != nil && range(in: count).count <= 3 * Self.page
        if !stays { first = max(0, count - Self.page) }
        end = nil
    }

    mutating func addEarlier(in count: Int) {
        first = max(0, range(in: count).lowerBound - Self.page)
    }

    mutating func addLater(in count: Int) {
        guard let end else { return }
        self.end = end + Self.page >= count ? nil : end + Self.page
    }

    /// Makes sure a message is among them.
    mutating func show(_ index: Int, of count: Int) {
        guard !range(in: count).contains(index) else { return }
        first = max(0, index - Self.page / 2)
        end = index + Self.page >= count ? nil : index + Self.page
    }
}
