import AVFoundation

/// Reads a book aloud, from any place in it, and says which word it's at.
@Observable
final class BookSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var isSpeaking = false
    private(set) var isPaused = false
    /// The word being said, counted from the text's first letter.
    private(set) var word: NSRange?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var text = "" as NSString
    @ObservationIgnored private var voice: AVSpeechSynthesisVoice?
    /// What's being said, and where in the text it begins.
    @ObservationIgnored private var current: (utterance: AVSpeechUtterance, start: Int)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func start(_ text: NSString, from place: Int) {
        stop()
        self.text = text
        // The language of a page of it: names and numbers don't say.
        let sample = text.substring(with: NSRange(location: min(place, text.length), length: min(2_000, text.length - min(place, text.length))))
        voice = VoiceManager.voice(for: sample)
        isSpeaking = true
        say(from: place)
    }

    func pauseOrGoOn() {
        guard isSpeaking else { return }
        if isPaused { synthesizer.continueSpeaking() } else { synthesizer.pauseSpeaking(at: .word) }
        isPaused.toggle()
    }

    func stop() {
        current = nil
        isSpeaking = false
        isPaused = false
        word = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// From `place` to the end of its line; nil past the end.
    nonisolated static func paragraph(at place: Int, in text: NSString) -> NSRange? {
        guard place >= 0, place < text.length else { return nil }
        return NSRange(location: place, length: NSMaxRange(text.lineRange(for: NSRange(location: place, length: 0))) - place)
    }

    /// The beginning of the word at `place`: the first line on the screen may
    /// go on with one divided at the end of the line before.
    nonisolated static func wordStart(at place: Int, in text: NSString) -> Int {
        let place = min(max(0, place), text.length)
        let near = NSRange(location: max(0, place - 40), length: min(40, place))
        let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: near)
        if space.location != NSNotFound { return NSMaxRange(space) }
        // No word is that long: they're written without spaces.
        return place <= 40 ? 0 : place
    }

    /// A paragraph at a time, so there's one utterance to follow.
    private func say(from place: Int) {
        guard let range = Self.paragraph(at: place, in: text) else { return stop() }
        let utterance = AVSpeechUtterance(string: text.substring(with: range))
        utterance.rate = SpokenVoice.rate()
        utterance.voice = voice
        utterance.postUtteranceDelay = 0.25
        current = (utterance, range.location)
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current, ObjectIdentifier(current.utterance) == id else { return }
            word = NSRange(location: current.start + range.location, length: range.length)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance), length = utterance.speechString.utf16.count
        Task { @MainActor in
            guard let current, ObjectIdentifier(current.utterance) == id else { return }
            say(from: current.start + length)
        }
    }
}
