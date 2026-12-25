import XCTest
@testable import LocalMind

final class PodcastTests: XCTestCase {
    private func read(_ reply: String) -> [String] {
        PodcastWriting.read(reply).map { "\($0.speaker) \($0.text)" }
    }

    func testTheLinesAreRead() {
        XCTAssertEqual(read("Here is the script:\n\nA: Why bees?\nB: They feed us. *(laughs)* Really.\n\nA: All of us?\nAll?\nB: A third."),
                       ["0 Why bees?", "1 They feed us. Really.", "0 All of us? All?", "1 A third."])
    }

    func testHostsByAnyName() {
        XCTAssertEqual(read("**Anna:** Hi [music] there.\n**Ben**: Hello.\n---\n**Anna:** So?\n**Ben:** Remember this: plant flowers."),
                       ["0 Hi there.", "1 Hello.", "0 So?", "1 Remember this: plant flowers."])
        XCTAssertEqual(read("Host 1: One.\nHost 2: Two."), ["0 One.", "1 Two."])
        XCTAssertEqual(read("B: First.\nA: Then?\nB: Yes.\nA: Good."), ["1 First.", "0 Then?", "1 Yes.", "0 Good."])
        XCTAssertEqual(read("А: Защо?\nБ: Защото.\nА: А?\nБ: Да."), ["0 Защо?", "1 Защото.", "0 А?", "1 Да."])
    }

    func testWhatIsNoConversationGivesNothing() {
        XCTAssertEqual(read("I can't help with that."), [])
        XCTAssertEqual(read("<think>A: hm\nB: hm</think>"), [])
        XCTAssertEqual(read("A: Only me.\nA: Still me."), [])
    }

    func testTheLineBeingSaid() {
        XCTAssertEqual(Podcast.line(at: 0, starts: [0, 4, 9]), 0)
        XCTAssertEqual(Podcast.line(at: 4, starts: [0, 4, 9]), 1)
        XCTAssertEqual(Podcast.line(at: 99, starts: [0, 4, 9]), 2)
        XCTAssertNil(Podcast.line(at: 1, starts: []))
        XCTAssertEqual(Podcast.clock(65.7), "1:05")
    }

    func testHostsInOtherShapes() {
        func shown(_ reply: String) -> [String] { PodcastWriting.read(reply).map { "\($0.speaker) \($0.text)" } }
        let expected = ["0 Hi.", "1 Hello.", "0 So?", "1 Yes."]
        for reply in [
            "**Host A (excited):** Hi.\n**Host B (calm):** Hello.\n**Host A:** So?\n**Host B:** Yes.",
            "A: Hi. B: Hello. A: So? B: Yes.",
            "[A]: Hi.\n[B]: Hello.\n[A]: So?\n[B]: Yes.",
            "Anne-Marie: Hi.\nJoão: Hello.\nAnne-Marie: So?\nJoão: Yes.",
            "A：Hi.\nB：Hello.\nA：So?\nB：Yes.\n\n---\nEnd of the episode"
        ] { XCTAssertEqual(shown(reply), expected, reply) }
        XCTAssertEqual(shown("A: Hi.\nB: Hello.\nRemember This: bees matter."), ["0 Hi.", "1 Hello. Remember This: bees matter."])
    }

    /// What's shown to be changed by hand is read back as it was.
    func testTheWordsAreReadBack() {
        let podcast = Podcast(title: "Bees", lines: [
            .init(speaker: 0, text: "Why bees?"), .init(speaker: 1, text: "Remember this: they feed us."),
            .init(speaker: 0, text: "So: what now?"), .init(speaker: 0, text: "Really."), .init(speaker: 1, text: "Plant something.")
        ])
        XCTAssertEqual(PodcastWriting.read(podcast.transcript), podcast.lines)
        // Beginning with B, B is still B.
        let turned = Podcast(title: "Bees", lines: [.init(speaker: 1, text: "Hello."), .init(speaker: 0, text: "Hi."), .init(speaker: 1, text: "So.")])
        XCTAssertEqual(PodcastWriting.read(turned.transcript), turned.lines)
    }
}
