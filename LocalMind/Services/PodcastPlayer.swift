import AVFoundation
import MediaPlayer

/// Has the model write a podcast. Goes on with the window closed.
@Observable
final class PodcastMaker {
    static let shared = PodcastMaker()
    /// One chosen in ⌘K, for the window to open.
    var chosenID: UUID?

    /// Asked for from an answer or a document; the window starts on it.
    var wanted: (title: String, text: String)?
    private(set) var making: String?
    private(set) var lineCount = 0
    var failure: String?
    /// Asks for the same once more.
    private(set) var again: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?

    func make(_ title: String, from text: String?, lines: Int, dataStore: DataStore, aiManager: AIServiceManager, then: @escaping (Podcast) -> Void) {
        guard making == nil else { return }
        again = { [weak self] in self?.make(title, from: text, lines: lines, dataStore: dataStore, aiManager: aiManager, then: then) }
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        making = title
        lineCount = 0
        failure = nil
        // Kept from another profile, were they to change meanwhile.
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        task = Task {
            defer { making = nil }
            let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 40_000))
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: PodcastWriting.prompt(
                        topic: title, text: text.map { StudyCards.sample(of: $0, limit: limit) }, lines: lines,
                        language: WritingLanguage.name(of: text ?? title)
                    ))],
                    systemPrompt: PodcastWriting.instructions,
                    modelOverride: nil,
                    parameters: aiManager.writingParameters(temperature: 0.7),
                    tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        if $0.contains("\n") { lineCount = PodcastWriting.read(reply).count }
                    }
                )
                try Task.checkCancellation()
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                let written = PodcastWriting.read(await aiManager.withoutStrayWords(reply, source: text ?? title))
                guard written.count > 1 else {
                    failure = "The model didn't write a conversation. Try again, or choose a larger model."
                    return
                }
                let podcast = Podcast(title: title.prefix(1).uppercased() + title.dropFirst(), lines: written)
                dataStore.savePodcast(podcast)
                then(podcast)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    func stop() { task?.cancel() }
}

/// Speaks a podcast into its file where that isn't done yet, and plays it.
/// Plays on with the window closed or behind the chat.
@Observable
final class PodcastPlayer {
    static let shared = PodcastPlayer()

    private(set) var podcast: Podcast?
    private(set) var track: PodcastSound.Track?
    /// The line being recorded, until all are.
    private(set) var recording: Int?
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var failure: String?
    var speed: Float = 1 {
        didSet {
            player?.rate = speed
            showNowPlaying()
        }
    }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var hasCommands = false

    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 2]

    var length: Double { track?.length ?? 0 }
    var line: Int? { track.flatMap { Podcast.line(at: time, starts: $0.starts) } }

    /// Makes `podcast` the one to play. The one playing goes on being so.
    func open(_ podcast: Podcast, again: Bool = false) {
        guard again || self.podcast?.id != podcast.id || (track == nil && recording == nil) else { return }
        close()
        self.podcast = podcast
        if again { PodcastSound.remove(podcast.id) }
        if let track = PodcastSound.track(for: podcast.id) { return load(podcast, track) }
        recording = 0
        task = Task {
            do {
                let track = try await PodcastSound.make(podcast) { line in
                    Task { @MainActor in
                        if self.podcast?.id == podcast.id, self.recording != nil { self.recording = line }
                    }
                }
                guard !Task.isCancelled else { return }
                load(podcast, track)
            } catch {
                guard !Task.isCancelled else { return }
                recording = nil
                failure = error.localizedDescription
            }
        }
    }

    func close() {
        task?.cancel()
        task = nil
        pause()
        player = nil
        podcast = nil
        track = nil
        recording = nil
        failure = nil
        time = 0
        if hasCommands { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    }

    private func load(_ podcast: Podcast, _ track: PodcastSound.Track) {
        recording = nil
        do {
            let player = try AVAudioPlayer(contentsOf: PodcastSound.file(for: podcast.id))
            player.enableRate = true
            player.prepareToPlay()
            self.player = player
            self.track = track
        } catch {
            failure = error.localizedDescription
        }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard let player else { return }
        // From the end, it starts over.
        if time >= length - 0.2 { seek(to: 0) }
        player.rate = speed
        guard player.play() else { return }
        isPlaying = true
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { PodcastPlayer.shared.tick() }
        }
        addCommands()
        showNowPlaying()
    }

    func pause() {
        clock?.invalidate()
        clock = nil
        guard isPlaying else { return }
        player?.pause()
        time = player?.currentTime ?? time
        isPlaying = false
        showNowPlaying()
    }

    func seek(to moment: Double) {
        guard let player else { return }
        time = min(max(0, moment), max(0, length - 0.05))
        player.currentTime = time
        showNowPlaying()
    }

    func skip(_ seconds: Double) { seek(to: time + seconds) }

    private func tick() {
        guard let player else { return }
        if player.isPlaying {
            time = player.currentTime
        } else {
            // It has come to its end.
            clock?.invalidate()
            clock = nil
            isPlaying = false
            time = length
            showNowPlaying()
        }
    }

    // MARK: - The keyboard's play key, headphones and Control Center

    private func addCommands() {
        guard !hasCommands else { return }
        hasCommands = true
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PodcastPlayer) -> Void) {
            command.addTarget { _ in
                Task { @MainActor in action(.shared) }
                return .success
            }
        }
        on(center.playCommand) { $0.play() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.toggle() }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        on(center.skipForwardCommand) { $0.skip(15) }
        on(center.skipBackwardCommand) { $0.skip(-15) }
    }

    private func showNowPlaying() {
        guard hasCommands, let podcast else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: podcast.title,
            MPMediaItemPropertyArtist: "LocalMind",
            MPMediaItemPropertyPlaybackDuration: length,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        center.playbackState = isPlaying ? .playing : .paused
    }
}
