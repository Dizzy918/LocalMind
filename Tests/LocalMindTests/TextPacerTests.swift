import XCTest
@testable import LocalMind

@MainActor
final class TextPacerTests: XCTestCase {
    func testTheFirstPieceShowsAtOnceAndTheRestTogether() {
        var shown: [String] = []
        let pacer = TextPacer(interval: { _ in .seconds(60) }) { shown.append($0) }
        for piece in ["One", " two", " three"] { pacer.add(piece) }
        XCTAssertEqual(shown, ["One"])
        pacer.flush()
        XCTAssertEqual(shown, ["One", " two three"])
        pacer.flush()
        XCTAssertEqual(shown.count, 2, "Nothing was waiting")
    }

    func testWhatIsWaitingShowsByItself() async throws {
        var shown = ""
        let pacer = TextPacer(interval: { _ in .milliseconds(20) }) { shown += $0 }
        pacer.add("One")
        pacer.add(" two")
        let deadline = Date().addingTimeInterval(5)
        while shown != "One two", Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(shown, "One two")
    }

    func testPiecesAfterAPauseShowAtOnce() {
        var shown: [String] = []
        let pacer = TextPacer(interval: { _ in .zero }) { shown.append($0) }
        pacer.add("One")
        pacer.add(" two")
        XCTAssertEqual(shown, ["One", " two"])
    }

    func testDiscardedTextNeverShows() async throws {
        var shown = ""
        let pacer = TextPacer(interval: { _ in .milliseconds(10) }) { shown += $0 }
        pacer.add("One")
        pacer.add(" two")
        pacer.discard()
        try await Task.sleep(for: .milliseconds(50))
        pacer.flush()
        XCTAssertEqual(shown, "One")
    }

    func testLongAnswersAreDrawnLessOften() {
        XCTAssertEqual(TextPacer.interval(afterShowing: 0), .milliseconds(50))
        XCTAssertEqual(TextPacer.interval(afterShowing: 20_000), .milliseconds(100))
        XCTAssertEqual(TextPacer.interval(afterShowing: 1_000_000), .milliseconds(200))
    }
}
