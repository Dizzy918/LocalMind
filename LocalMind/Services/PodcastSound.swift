@preconcurrency import AVFoundation

/// Speaks a podcast into a sound file, each line in its host's voice.
nonisolated enum PodcastSound {
    enum Failure: LocalizedError {
        case noVoice, silent

        var errorDescription: String? {
            switch self {
            case .noVoice: "This Mac has no voice for the language of this podcast. Add one in System Settings → Accessibility, where the voice for reading aloud is chosen."
            case .silent: "The Mac’s voice said nothing. Try again."
            }
        }
    }

    /// Where the lines begin, kept beside the sound.
    struct Track: Codable, Sendable {
        var starts: [Double]
        var length: Double
    }

    /// In the caches: it can be made again from the lines, and isn't worth
    /// its size in a backup.
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LocalMind/Podcasts", isDirectory: true)

    static func file(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).m4a") }
    private static func trackFile(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    static func track(for id: UUID) -> Track? {
        guard FileManager.default.fileExists(atPath: file(for: id).path),
              let data = try? Data(contentsOf: trackFile(for: id)) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: data)
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(for: id))
        try? FileManager.default.removeItem(at: trackFile(for: id))
    }

    /// Two voices of the text's language that are easy to tell apart, the
    /// best there are. With one alone, the other host is it, a little higher.
    static func voices(for text: String) -> (voices: [AVSpeechSynthesisVoice], pitches: [Float])? {
        guard let first = VoiceManager.voice(for: text) else { return nil }
        let language = first.language.prefix { $0 != "-" }
        let others = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.prefix { $0 != "-" } == language && $0.identifier != first.identifier && $0.name != first.name
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
                // The old robotic ones that come with English.
                && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis.voice")
        }
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            voice.quality.rawValue * 4 + (voice.gender != first.gender ? 2 : 0) + (voice.language == first.language ? 1 : 0)
        }
        guard let second = others.max(by: { rank($0) < rank($1) }) else { return ([first, first], [1.12, 0.94]) }
        return ([second, first], [1, 1])
    }

    /// Whether the voices are the small ones every Mac comes with.
    static func soundsPlain(_ podcast: Podcast) -> Bool {
        voices(for: podcast.lines.map(\.text).joined(separator: " "))?.voices.contains { $0.quality == .default } ?? false
    }

    @concurrent static func make(_ podcast: Podcast, progress: @escaping @Sendable (Int) -> Void) async throws -> Track {
        guard let hosts = voices(for: podcast.lines.map(\.text).joined(separator: " ")) else { throw Failure.noVoice }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unfinished = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: unfinished) }

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false) else { throw Failure.silent }
        var track = Track(starts: [], length: 0)
        do {
            let output = try AVAudioFile(forWriting: unfinished, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let speaker = LineSpeaker()
            var frames = 0
            for (index, line) in podcast.lines.enumerated() {
                try Task.checkCancellation()
                progress(index)
                track.starts.append(Double(frames) / format.sampleRate)
                let spoken = try await speaker.speak(VoiceManager.speakableText(from: line.text), voice: hosts.voices[line.speaker % 2], pitch: hosts.pitches[line.speaker % 2])
                for piece in spoken {
                    guard let converted = convert(piece, to: format) else { continue }
                    try output.write(from: converted)
                    frames += Int(converted.frameLength)
                }
                // A breath before the other one speaks.
                if let pause = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_400) {
                    pause.frameLength = 8_400
                    if let samples = pause.floatChannelData { samples[0].update(repeating: 0, count: 8_400) }
                    try output.write(from: pause)
                    frames += 8_400
                }
            }
            guard frames > podcast.lines.count * 8_400 else { throw Failure.silent }
            track.length = Double(frames) / format.sampleRate
        }
        remove(podcast.id)
        try FileManager.default.moveItem(at: unfinished, to: file(for: podcast.id))
        try JSONEncoder().encode(track).write(to: trackFile(for: podcast.id))
        return track
    }

    /// Voices come in formats of their own.
    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format),
              let result = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 1_024
              ) else { return nil }
        var isGiven = false
        var error: NSError?
        converter.convert(to: result, error: &error) { _, status in
            guard !isGiven else {
                status.pointee = .endOfStream
                return nil
            }
            isGiven = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && result.frameLength > 0 ? result : nil
    }
}

/// One line at a time from the Mac's voice, as sound rather than aloud.
private nonisolated final class LineSpeaker: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var pieces: [AVAudioPCMBuffer] = []
    private var waiting: CheckedContinuation<[AVAudioPCMBuffer], Error>?
    private var line = 0
    private var utterance: ObjectIdentifier?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, voice: AVSpeechSynthesisVoice, pitch: Float) async throws -> [AVAudioPCMBuffer] {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return [] }
        let current = lock.withLock {
            line += 1
            pieces = []
            return line
        }
        // A voice that's gone from the disk never says it's done.
        let limit = Task {
            try await Task.sleep(for: .seconds(30))
            self.finish(current, with: .failure(PodcastSound.Failure.silent))
        }
        defer { limit.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting = continuation }
            DispatchQueue.main.async {
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice
                utterance.pitchMultiplier = pitch
                self.lock.withLock { self.utterance = ObjectIdentifier(utterance) }
                self.synthesizer.write(utterance) { [weak self] buffer in
                    self?.take(buffer, of: current)
                }
            }
        }
    }

    private func take(_ buffer: AVAudioBuffer, of number: Int) {
        guard let piece = buffer as? AVAudioPCMBuffer else { return }
        // An empty one is the end.
        if piece.frameLength == 0 {
            finish(number, with: .success(()))
        } else if let copy = Self.copy(of: piece) {
            lock.withLock { if line == number { pieces.append(copy) } }
        }
    }

    /// macOS 27 sends no empty piece at the end: each line waited out its 30
    /// seconds, and the podcast was given up as silent.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ended = lock.withLock { self.utterance == ObjectIdentifier(utterance) ? line : nil }
        guard let ended else { return }
        // The pieces come on another thread, and the last may be on its way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.finish(ended, with: .success(())) }
    }

    private func finish(_ number: Int, with result: Result<Void, Error>) {
        let (continuation, spoken) = lock.withLock { () -> (CheckedContinuation<[AVAudioPCMBuffer], Error>?, [AVAudioPCMBuffer]) in
            guard number == line else { return (nil, []) }
            defer { waiting = nil }
            return (waiting, pieces)
        }
        continuation?.resume(with: result.map { spoken })
    }

    /// The synthesizer may fill the same one again.
    private static func copy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let sourceData = source.mData, let targetData = target.mData else { return nil }
            memcpy(targetData, sourceData, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }
}
