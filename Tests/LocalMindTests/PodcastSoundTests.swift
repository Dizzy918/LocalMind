import AVFoundation
import XCTest
@testable import LocalMind

final class PodcastSoundTests: XCTestCase {
    /// The Mac's own voices say each line, one after the other.
    func testItIsSpoken() async throws {
        let podcast = Podcast(title: "Bees", lines: [
            Podcast.Line(speaker: 0, text: "Why should anyone care about bees?"),
            Podcast.Line(speaker: 1, text: "Because a third of our food needs them."),
            Podcast.Line(speaker: 0, text: "I had no idea."),
        ])
        guard PodcastSound.voices(for: podcast.lines[0].text) != nil else { throw XCTSkip("no voice for English on this Mac") }
        let track = try await PodcastSound.make(podcast) { _ in }
        defer { PodcastSound.remove(podcast.id) }
        XCTAssertEqual(track.starts.count, 3)
        XCTAssertGreaterThan(track.starts[1], 1)
        XCTAssertGreaterThan(track.starts[2], track.starts[1] + 1)
        XCTAssertGreaterThan(track.length, track.starts[2] + 0.5)
        XCTAssertEqual(try AVAudioPlayer(contentsOf: PodcastSound.file(for: podcast.id)).duration, track.length, accuracy: 0.3)
        PodcastSound.remove(podcast.id)
        XCTAssertNil(PodcastSound.track(for: podcast.id))
    }
}
