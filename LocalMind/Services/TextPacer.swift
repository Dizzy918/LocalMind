import Foundation

/// Hands streamed text to the screen in small batches.
///
/// A fast model sends a hundred or more pieces a second, and each one had
/// the whole answer read as Markdown and laid out again, far more often than
/// a display shows it. The first piece goes out at once, and so does any
/// piece that comes after a pause; what arrives in between waits for the
/// next turn, which is later the longer the answer already is.
@MainActor
final class TextPacer {
    private let interval: (Int) -> Duration
    private let show: (String) -> Void
    private var waiting = ""
    private var shownLength = 0
    private var lastShown: ContinuousClock.Instant?
    private var turn: Task<Void, Never>?

    /// - Parameter show: takes the next stretch of text, to be added after
    ///   what it was given before.
    init(
        interval: @escaping (Int) -> Duration = TextPacer.interval(afterShowing:),
        show: @escaping (String) -> Void
    ) {
        self.interval = interval
        self.show = show
    }

    /// Twenty times a second for most answers, down to five for very long ones.
    nonisolated static func interval(afterShowing length: Int) -> Duration {
        .milliseconds(min(200, max(50, length / 200)))
    }

    func add(_ piece: String) {
        guard !piece.isEmpty else { return }
        waiting += piece
        guard turn == nil else { return }
        let pause = interval(shownLength)
        guard let lastShown, case let passed = ContinuousClock.now - lastShown, passed < pause else {
            flush()
            return
        }
        turn = Task { [weak self] in
            try? await Task.sleep(for: pause - passed)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Shows what's still waiting now. Call it before reading the text back.
    func flush() {
        turn?.cancel()
        turn = nil
        guard !waiting.isEmpty else { return }
        let piece = waiting
        waiting = ""
        shownLength += piece.utf8.count
        lastShown = .now
        show(piece)
    }

    /// Drops what's waiting, for text that's no longer wanted.
    func discard() {
        turn?.cancel()
        turn = nil
        waiting = ""
    }
}
