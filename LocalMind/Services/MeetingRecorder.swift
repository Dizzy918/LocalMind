//
//  MeetingRecorder.swift
//  LocalMind
//
//  Records a meeting, a lecture or a thought, has the Mac write down what was
//  said, and asks for it to be written up in a new chat. Kept outside any
//  window, so another chat or a closed window doesn't end it.
//

import AppKit
import AVFoundation

/// What picks up the sound. Tests, which have no microphone, swap it out.
@MainActor
protocol SoundRecorder: AnyObject {
    /// Seconds recorded, without the pauses.
    var seconds: TimeInterval { get }
    /// How loud it is now, from 0 to 1.
    var level: Double { get }
    var isGoing: Bool { get }
    func go() -> Bool
    func hold()
    func finish()
}

@MainActor
final class MicrophoneRecorder: SoundRecorder {
    private let recorder: AVAudioRecorder

    init(to file: URL) throws {
        recorder = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        recorder.isMeteringEnabled = true
    }

    var seconds: TimeInterval { recorder.currentTime }
    var isGoing: Bool { recorder.isRecording }
    var level: Double {
        guard recorder.isRecording else { return 0 }
        recorder.updateMeters()
        return max(0, min(1, (Double(recorder.averagePower(forChannel: 0)) + 50) / 45))
    }

    func go() -> Bool { recorder.record() }
    func hold() { recorder.pause() }
    func finish() { recorder.stop() }
}

@MainActor @Observable
final class MeetingRecorder {
    static let shared: MeetingRecorder = {
        let recorder = MeetingRecorder()
        #if DEBUG
        if isPretend { recorder.pretend() }
        #endif
        return recorder
    }()

    /// Without the Mac writing down what's said there's nothing to offer.
    static var isOffered: Bool {
        #if DEBUG
        if isPretend { return true }
        #endif
        return RecordingText.isAvailable
    }

    enum Phase: Equatable {
        case idle
        case recording(isPaused: Bool)
        /// Being written down, and how much of it is.
        case writing(Double?)
        /// Recorded and not written up: it was called off, went wrong, or
        /// the app was quit. Why, if there's something to say.
        case waiting(URL, String?)
    }

    private(set) var phase = Phase.idle
    /// Why it can't record.
    var problem: String?

    @ObservationIgnored private var recorder: (any SoundRecorder)?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var profile: UUID?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var watch: Timer?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    // Swapped out by tests.
    @ObservationIgnored var folder = AppFolder.support
        .appendingPathComponent("LocalMind/Recordings", isDirectory: true)
    @ObservationIgnored var makeRecorder: (URL) throws -> any SoundRecorder = { try MicrophoneRecorder(to: $0) }
    @ObservationIgnored var askForMicrophone: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    @ObservationIgnored var write: (URL, @escaping @Sendable (Double) -> Void) async -> String? = {
        await RecordingText.text(of: $0, progress: $1)
    }
    @ObservationIgnored var ask: (Conversation) -> Void = {
        NotificationCenter.default.post(name: .askInNewChat, object: $0)
    }

    init() {
        let center = NotificationCenter.default
        // It belongs to whoever started it. It waits for them.
        center.addObserver(forName: .profileSignedOut, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.letGo() }
        }
        // Without its end the file can't be opened.
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.letGo() }
        }
    }

    var seconds: TimeInterval { recorder?.seconds ?? 0 }
    var level: Double { recorder?.level ?? 0 }

    // MARK: - Recording

    func start(for profile: UUID?) async {
        guard let profile else { return }
        problem = nil
        switch phase {
        case .idle, .recording: break
        // One that waits to be written up goes on waiting. Before, nothing
        // happened, and the meeting wasn't recorded.
        case .waiting: later()
        case .writing:
            problem = "The last recording is still being written down. To record now, choose Not Now beside it; it can be written up later."
        }
        guard phase == .idle, problem == nil else { return }
        guard await askForMicrophone() else {
            problem = "LocalMind may not use the microphone. Allow it in System Settings → Privacy & Security → Microphone."
            lookForWaiting(for: profile)
            return
        }
        // Asked for twice while the question was on screen.
        guard phase == .idle else { return }
        do {
            let mine = home(of: profile)
            try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
            let file = mine.appendingPathComponent(Self.name(at: Date())).appendingPathExtension("m4a")
            let recorder = try makeRecorder(file)
            guard recorder.go() else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            self.file = file
            self.profile = profile
        } catch {
            problem = "The recording couldn’t be started. Check that a microphone is connected, in System Settings → Sound → Input."
            return
        }
        phase = .recording(isPaused: false)
        // A Mac left alone in a meeting went to sleep partway through.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording")
        let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkItGoesOn() }
        }
        RunLoop.main.add(watch, forMode: .common)
        self.watch = watch
    }

    func pauseOrGoOn() {
        guard case .recording(let isPaused) = phase, let recorder else { return }
        if isPaused {
            guard recorder.go() else { return }
        } else {
            recorder.hold()
        }
        phase = .recording(isPaused: !isPaused)
    }

    /// Ends the recording and has it written up.
    func stop() {
        guard case .recording = phase, let file else { return }
        endSound()
        writeUp(file)
    }

    func discard() {
        guard let file else { return }
        writing?.cancel()
        endSound()
        try? FileManager.default.removeItem(at: file)
        self.file = nil
        phase = .idle
        lookForWaiting(for: profile)
    }

    /// The microphone was taken away: what there is gets written up.
    func checkItGoesOn() {
        guard phase == .recording(isPaused: false), recorder?.isGoing == false else { return }
        stop()
    }

    private func endSound() {
        recorder?.finish()
        recorder = nil
        watch?.invalidate()
        watch = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Leaves it as it is, to be found again.
    private func letGo() {
        writing?.cancel()
        endSound()
        file = nil
        profile = nil
        problem = nil
        phase = .idle
    }

    // MARK: - Writing it up

    func writeUp(_ recording: URL) {
        file = recording
        phase = .writing(nil)
        writing?.cancel()
        writing = Task {
            let text = await write(recording) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.file == recording, case .writing(let known) = self.phase else { return }
                    self.phase = .writing(max(fraction, known ?? 0))
                }
            }
            guard !Task.isCancelled, file == recording else { return }
            guard let text else {
                phase = .waiting(recording, RecordingText.failureReason)
                return
            }
            ask(Self.chat(about: text, named: recording.deletingPathExtension().lastPathComponent))
            putAway(recording)
            file = nil
            phase = .idle
            lookForWaiting(for: profile)
        }
    }

    func stopWriting() {
        guard case .writing = phase, let file else { return }
        writing?.cancel()
        phase = .waiting(file, nil)
    }

    /// Leaves it out of the way until the app is opened again.
    func later() {
        guard case .waiting = phase else { return }
        file = nil
        phase = .idle
    }

    /// The question for a new chat. Long meetings are read to their end.
    nonisolated static func chat(about text: String, named name: String) -> Conversation {
        let attachment = ComposerAttachment.whole(name: name, text: text)
        var question = ChatMessage(role: .user, content: ComposerAttachment.message(text: request, attachments: [attachment]))
        question.wholeReading = WholeReading()
        return Conversation(title: name, messages: [question])
    }

    nonisolated static let request = """
        Write up this recording, in the language it was spoken in. Start with what it was about in two or three sentences. \
        Then list the main points, what was decided, and what has to be done, with who does it and by when if that was said. \
        Leave out a part there’s nothing for, and don’t guess: speech written down by a computer has wrong words in it.
        """

    // MARK: - The files

    private func home(of profile: UUID) -> URL {
        folder.appendingPathComponent(profile.uuidString, isDirectory: true)
    }

    private static let writtenFolder = "Written Up"
    /// How long the sound is kept once it's written up.
    nonisolated static let daysKept = 30

    /// "Recording 2026-12-24 at 14.05.09"
    nonisolated static func name(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Recording " + formatter.string(from: date)
    }

    /// The sound stays a while: words are misheard, and there's no second
    /// chance at a meeting.
    private func putAway(_ recording: URL) {
        let written = recording.deletingLastPathComponent().appendingPathComponent(Self.writtenFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: written, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: recording, to: written.appendingPathComponent(recording.lastPathComponent))
    }

    /// Offers the newest recording that was never written up, and throws out
    /// the sound of old ones that were.
    func lookForWaiting(for profile: UUID?) {
        guard phase == .idle, let profile else { return }
        let files = FileManager.default
        func recordings(in folder: URL) -> [URL] {
            ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "m4a" }
        }
        let mine = home(of: profile)
        let oldest = Date().addingTimeInterval(-Double(Self.daysKept) * 86_400)
        for old in recordings(in: mine.appendingPathComponent(Self.writtenFolder)) {
            guard let date = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            if date < oldest { try? files.removeItem(at: old) }
        }
        guard let newest = recordings(in: mine).max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return }
        self.profile = profile
        file = newest
        phase = .waiting(newest, nil)
    }

    func showInFinder() {
        if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    #if DEBUG
    /// UI tests run on Macs without a microphone or speech models.
    private static var isPretend: Bool { UserDefaults.standard.bool(forKey: "uitestRecording") }

    private final class PretendRecorder: SoundRecorder {
        private let started = Date()
        private(set) var isGoing = false
        var seconds: TimeInterval { Date().timeIntervalSince(started) }
        var level: Double { 0.7 }
        func go() -> Bool { isGoing = true; return true }
        func hold() { isGoing = false }
        func finish() { isGoing = false }
    }

    private func pretend() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Recordings-\(UUID().uuidString)")
        askForMicrophone = { true }
        makeRecorder = { file in
            try Data().write(to: file)
            return PretendRecorder()
        }
        write = { _, progress in
            progress(0.4)
            try? await Task.sleep(for: .seconds(3))
            return "[0:00] We open the new office in March.\n\n[0:12] Ana books the movers by Friday."
        }
    }
    #endif

    /// A deleted profile's recordings go with it.
    func forget(_ profile: UUID) {
        try? FileManager.default.removeItem(at: home(of: profile))
    }
}
