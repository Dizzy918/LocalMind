//
//  VoiceManager.swift
//  LocalMind
//

import Foundation
import Speech
import AVFoundation
import NaturalLanguage

@MainActor
@Observable
final class VoiceManager: NSObject, SFSpeechRecognizerDelegate, AVSpeechSynthesizerDelegate {

    // MARK: - Speech Synthesis (Output)
    private let synthesizer = AVSpeechSynthesizer()
    var isSpeaking = false
    /// What is being read now, for showing it.
    private(set) var readingText = ""
    /// The utterances being read or waiting their turn. A new answer stops
    /// the previous one, and that one's "cancelled" callbacks land after the
    /// new one started: only callbacks for these count.
    @ObservationIgnored private var queue: [AVSpeechUtterance] = []
    /// The answer being read while it's written; nil when there's none.
    @ObservationIgnored private var following: SpokenAnswer?
    /// The reading was stopped partway through an answer still coming in:
    /// the rest of that one stays silent.
    @ObservationIgnored private var isSilenced = false
    @ObservationIgnored private var lastLook: ContinuousClock.Instant?
    /// Stands in for the Mac's voice in tests.
    @ObservationIgnored var speaker: ((AVSpeechUtterance) -> Void)?

    // MARK: - Speech Recognition (Input)
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    var isRecording = false
    var audioLevel: Float = 0
    var transcribedText = ""
    /// The recording's text so far, across the recognizer starting over.
    @ObservationIgnored private var dictation = DictatedText()
    var isTranscriptionFinal = false
    var errorMessage: String?

    private var hasRequestedPermissions = false

    /// Whether the input node has our tap. Installing a second tap on the
    /// bus raises an exception that ends the app, and the engine can be
    /// stopped while the tap is still there: when it fails to start, or when
    /// macOS stops it because the audio device changed. Removing the tap only
    /// while the engine was running left it behind in those cases, so the
    /// next recording crashed.
    private var tapInstalled = false

    private var configurationObserver: (any NSObjectProtocol)?

    /// Identifies the current recording. Callbacks from a recognition task
    /// that was stopped or replaced still arrive afterwards; without this a
    /// late one overwrote the new transcript (in Voice Mode that re-sent the
    /// previous utterance) or tore down the recording that had just started.
    private var recordingID = UUID()

    override init() {
        super.init()
        synthesizer.delegate = self
        chooseRecognizer()
    }

    /// Takes up the dictation language, as set in Settings or by the Mac's
    /// own languages, when it isn't the one in use.
    private func chooseRecognizer() {
        let language = DictationLanguage.resolve(
            chosen: UserDefaults.standard.string(forKey: DictationLanguage.key) ?? "",
            preferred: Locale.preferredLanguages,
            supported: SFSpeechRecognizer.supportedLocales().map(\.identifier)
        )
        if let current = speechRecognizer, DictationLanguage.standard(current.locale.identifier) == language { return }
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: language))
        speechRecognizer?.delegate = self
    }

    // MARK: - Permissions

    func ensurePermissions() async -> Bool {
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        if speechStatus == .notDetermined {
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status)
                }
            }
            if status != .authorized {
                errorMessage = "Speech recognition permission denied. Enable it in System Settings → Privacy & Security → Speech Recognition."
                return false
            }
        } else if speechStatus != .authorized {
            errorMessage = "Speech recognition not authorized. Enable it in System Settings → Privacy & Security → Speech Recognition."
            return false
        }

        #if os(macOS)
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if micStatus == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted {
                errorMessage = "Microphone permission denied. Enable it in System Settings → Privacy & Security → Microphone."
                return false
            }
        } else if micStatus != .authorized {
            errorMessage = "Microphone not authorized. Enable it in System Settings → Privacy & Security → Microphone."
            return false
        }
        #endif

        hasRequestedPermissions = true
        return true
    }

    // MARK: - Text to Speech

    func speak(text: String) {
        guard !Self.speakableText(from: text).isEmpty else { return }
        stopSpeaking()
        enqueue(text, partOf: text)
    }

    /// Reads `text` after what is being read already, in the voice for the
    /// whole answer: a sentence of names and numbers doesn't say which
    /// language it's in.
    private func enqueue(_ text: String, partOf whole: String) {
        let spoken = Self.speakableText(from: text)
        guard !spoken.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.rate = SpokenVoice.rate()
        if let voice = Self.voice(for: text == whole ? spoken : Self.speakableText(from: whole)) {
            utterance.voice = voice
        }
        if queue.isEmpty { readingText = spoken }
        queue.append(utterance)
        isSpeaking = true
        if let speaker { speaker(utterance) } else { synthesizer.speak(utterance) }
    }

    // MARK: - Reading along

    /// A new answer is on its way, to be read as it comes in.
    func startFollowing() {
        following = nil
        isSilenced = false
        lastLook = nil
    }

    /// Reads what `answer`, the answer so far, has complete since the last
    /// time. The whole answer ends it, whether or not any of it came before.
    func follow(_ answer: String, isWhole: Bool) {
        guard !isSilenced else {
            if isWhole { startFollowing() }
            return
        }
        // The text changes with every word; a few looks a second will do.
        let now = ContinuousClock.now
        if !isWhole, let lastLook, now - lastLook < .milliseconds(200) { return }
        lastLook = now

        let shown = ChatGenerationService.withoutToolMarkers(answer.strippingThinkBlocks)
        guard var spoken = following ?? (isWhole || !shown.isEmpty ? SpokenAnswer() : nil) else { return }
        let isFirst = !spoken.hasStarted
        let piece = spoken.next(in: shown, isWhole: isWhole, first: 25)
        following = isWhole ? nil : spoken
        if let piece {
            if isFirst, !queue.isEmpty { silence() }
            enqueue(piece, partOf: shown)
        }
        if isWhole { startFollowing() }
        settle()
    }

    /// The answer ended without a message to read: nothing more will come.
    func stopFollowing() {
        startFollowing()
        settle()
    }

    /// Read aloud, pressed on an answer still coming in: from its start, and
    /// on to its end. It read what there was and stopped.
    func readAlong(_ answer: String) {
        stopSpeaking()
        startFollowing()
        following = SpokenAnswer()
        follow(answer, isWhole: false)
    }

    /// Whether the rest of the answer coming in is to be read.
    var isReadingAlong: Bool { following != nil }

    /// Whether an answer still coming in is being read.
    var isFollowing: Bool { following?.hasStarted == true }

    /// Speaking lasts from an answer's first sentence to its last, silences
    /// included, in which the model is slower than the voice.
    private func settle() {
        let speaks = !queue.isEmpty || isFollowing
        if isSpeaking != speaks { isSpeaking = speaks }
    }

    /// A voice for the text's own language. Every answer used to be read by
    /// an American English voice, so a reply in German or Japanese came out
    /// as gibberish. The user's regional variant wins when it matches (a
    /// British voice for someone whose Mac is set to en-GB).
    nonisolated static func voice(for text: String, chosen: AVSpeechSynthesisVoice? = SpokenVoice.chosen()) -> AVSpeechSynthesisVoice? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1000)))
        if let language = recognizer.dominantLanguage, language != .undetermined {
            let code = language.rawValue
            if let chosen, SpokenVoice.reads(chosen.language, code) { return chosen }
            if let regional = Locale.preferredLanguages.first(where: { $0 == code || $0.hasPrefix(code + "-") }),
               let voice = AVSpeechSynthesisVoice(language: regional) {
                return bestVoice(like: voice)
            }
            if let voice = AVSpeechSynthesisVoice(language: code) {
                return bestVoice(like: voice)
            }
        }
        if let chosen { return chosen }
        return AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode()).map(bestVoice(like:))
    }

    /// The best installed voice in `voice`'s language. macOS hands out the
    /// small built-in one even when a natural-sounding voice was downloaded
    /// in System Settings. The same voice wins over a different one.
    nonisolated static func bestVoice(like voice: AVSpeechSynthesisVoice) -> AVSpeechSynthesisVoice {
        let better = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == voice.language && $0.quality.rawValue > voice.quality.rawValue
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        guard let highest = better.map(\.quality.rawValue).max() else { return voice }
        let finest = better.filter { $0.quality.rawValue == highest }
        // "Samantha (Enhanced)" is Samantha.
        return finest.first { $0.name.hasPrefix(voice.name) } ?? finest[0]
    }

    /// The answer as it should sound: markdown is formatting, not words, so
    /// "**Note**" is read as "Note" rather than "asterisk asterisk Note", code
    /// blocks are skipped, links are read by their text, and reasoning stays
    /// silent.
    nonisolated static func speakableText(from markdown: String) -> String {
        // Code blocks are skipped, found as the chat finds them.
        var text = MarkdownFence.segments(of: markdown.strippingThinkBlocks)
            .map { segment -> String in
                switch segment {
                case .prose(let source):
                    let lines = InlineTags.replacing(in: MathText.plain(in: source.joined(separator: "\n")))
                        .replacingOccurrences(of: InlineTags.lineBreak, with: "\n").components(separatedBy: "\n")
                    return speakableTables(in: lines).joined(separator: "\n")
                case .code: return "\nCode omitted.\n"
                }
            }
            .joined(separator: "\n")
        func replace(_ pattern: String, with template: String, lines: Bool = false) {
            guard let regex = try? NSRegularExpression(
                pattern: pattern,
                options: lines ? [.anchorsMatchLines] : []
            ) else { return }
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: template
            )
        }
        // An address may have brackets in it: ".../Mars_(planet)".
        let address = "\\([^()]*(?:\\([^()]*\\)[^()]*)*\\)"
        replace("!\\[([^\\]]{0,2000})\\]" + address, with: "$1")                    // images → alt text
        replace("\\[([^\\]]{1,2000})\\]" + address, with: "$1")                     // links → their text
        // The numbers of an answer's sources: "Paris [1]." was read "Paris
        // one". A range such as "in [0, 1]" and an index in code are words.
        replace("(`[^`\\n]*`)|(?<=[^\\s\\[(])(?: ?\\\\?\\[\\^?[1-9]\\d{0,2}\\\\?\\]|\\\\?\\[\\^?[1-9]\\d{0,2}(?:, ?\\^?[1-9]\\d{0,2})+\\\\?\\])", with: "$1")
        replace("`([^`\\n]*)`", with: "$1")                                    // inline code
        replace("^[ \\t]*\\|?[ \\t]*:?-{3,}[-:| \\t]*(\\n|$)", with: "", lines: true) // rules, table separators
        replace("^[ \\t]*={3,}[ \\t]*(\\n|$)", with: "", lines: true)               // a title's underline
        replace("^[ \\t]*(\\*[ \\t]*){3,}(\\n|$)", with: "", lines: true)            // *** rules
        replace("^[ \\t]{0,3}#{1,6}[ \\t]+(.*?)([ \\t]+#+)?[ \\t]*$", with: "$1", lines: true) // headings
        replace("^[ \\t]*>[ \\t]?", with: "", lines: true)                           // quotes
        replace("^[ \\t]*[-*+][ \\t]+\\[[xX]\\][ \\t]+", with: "Done: ", lines: true)      // ticked tasks
        replace("^[ \\t]*[-*+][ \\t]+\\[ \\][ \\t]+", with: "", lines: true)              // open tasks
        replace("^[ \\t]*([-*+•]|\\d+[.)])[ \\t]+", with: "", lines: true)            // list markers
        text = MarkdownPlainText.withoutEmphasis(text)
        // A blank to fill in is a pause, not "underscore, underscore…".
        replace("(?<!\\w)_{2,}(?!\\w)", with: "…")
        replace("https?://\\S+", with: "link")                                 // bare URLs
        text = withoutEmoji(text)
        replace("\\n{3,}", with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Emoji are decoration in an answer, but were read by name: "✅ Done"
    /// came out as "white heavy check mark Done". Numbers in boxes keep the
    /// number, and an answer that is nothing but emoji is still read.
    nonisolated static func withoutEmoji(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value > 0x2000 && $0.properties.isEmoji }) else { return text }
        var result = ""
        for character in text {
            guard let first = character.unicodeScalars.first, first.properties.isEmoji,
                  first.properties.isEmojiPresentation || character.unicodeScalars.contains("\u{FE0F}") else {
                result.append(character)
                continue
            }
            if first.isASCII { result.unicodeScalars.append(first) }
            // The space that came before it is enough.
            else if result.last == " " { result.removeLast() }
        }
        let read = result
            .replacingOccurrences(of: "(?m)^[ \\t]+", with: "", options: .regularExpression)
        return read.contains(where: { !$0.isWhitespace }) ? read : text
    }

    /// Tables, found as the chat finds them, read a row at a time with
    /// commas between the cells. Other pipes, as in "|x| = 3", are left be.
    private nonisolated static func speakableTables(in lines: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < lines.count {
            if let found = MessageMarkdownView.table(in: lines, at: index) {
                result += ([found.0.header] + found.0.rows).map { $0.joined(separator: ", ") }
                index = found.1
            } else {
                result.append(lines[index])
                index += 1
            }
        }
        return result
    }

    func stopSpeaking() {
        if following != nil { isSilenced = true }
        following = nil
        silence()
        settle()
    }

    private func silence() {
        guard !queue.isEmpty else { return }
        queue = []
        if speaker == nil { synthesizer.stopSpeaking(at: .immediate) }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let started = self.queue.first(where: { ObjectIdentifier($0) == id }) else { return }
            self.readingText = started.speechString
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.utteranceEnded(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.utteranceEnded(id) }
    }

    func utteranceEnded(_ id: ObjectIdentifier) {
        queue.removeAll { ObjectIdentifier($0) == id }
        settle()
    }

    // MARK: - Speech to Text

    /// The recording waiting to begin, while macOS asks for permission.
    private var pendingStart: Task<Void, Never>?
    var isStarting: Bool { pendingStart != nil }

    func toggleRecording() {
        if isRecording || pendingStart != nil {
            stopRecording()
        } else {
            // The microphone would hear it, and write it down.
            stopSpeaking()
            pendingStart = Task { await startRecordingWithPermissions() }
        }
    }

    private func startRecordingWithPermissions() async {
        errorMessage = nil
        if !hasRequestedPermissions {
            let granted: Bool
            if let permissionCheck {
                granted = await permissionCheck()
            } else {
                granted = await ensurePermissions()
            }
            // Stopped while macOS was asking. Allowing it afterwards used to
            // open the microphone all the same, with Voice Mode long closed.
            if Task.isCancelled { return }
            if !granted {
                pendingStart = nil
                return
            }
        }
        pendingStart = nil
        startRecording()
    }

    /// Stands in for macOS's permission prompts in tests.
    @ObservationIgnored var permissionCheck: (() async -> Bool)?

    private func startRecording() {
        cleanupAudioEngine()
        chooseRecognizer()

        guard let speechRecognizer = speechRecognizer else {
            errorMessage = "Speech recognizer could not be created for your locale."
            return
        }

        guard speechRecognizer.isAvailable else {
            errorMessage = "Speech recognition isn't available right now. Try again in a moment."
            return
        }

        // Where macOS has no on-device model for the language, recognition
        // used to fall back to Apple's servers without a word. LocalMind
        // doesn't send anything off the Mac unasked, so it says so instead.
        guard speechRecognizer.supportsOnDeviceRecognition else {
            errorMessage = Self.noOnDeviceRecognitionMessage(for: speechRecognizer.locale)
            return
        }

        isTranscriptionFinal = false
        transcribedText = ""
        dictation = DictatedText()
        errorMessage = nil
        let recording = UUID()
        recordingID = recording

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        request.requiresOnDeviceRecognition = true

        recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)

        guard recordingFormat.sampleRate > 0 else {
            errorMessage = "No microphone found. Please connect a microphone and try again."
            return
        }

        removeTap()
        tapInstalled = true
        // Marked @Sendable, as is the one below: they're called on threads of
        // the system's own, and as main-actor closures, which they'd be
        // otherwise, a newer Swift stops the app for that.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { @Sendable [weak self] buffer, _ in
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let frames = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<frames { sum += channelData[i] * channelData[i] }
            let rms = sqrtf(sum / Float(max(frames, 1)))
            let level = max(0, min(1, rms * 4))
            nonisolated(unsafe) let buffer = buffer
            Task { @MainActor [weak self] in
                // Buffers still in flight after Stop must not reach a request
                // that was told the audio ended, nor light the level meter.
                guard let self, self.recordingID == recording, self.isRecording else { return }
                self.recognitionRequest?.append(buffer)
                self.audioLevel = level
            }
        }

        recognitionTask = speechRecognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            if let result = result {
                let text = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                Task { @MainActor [weak self] in
                    guard let self, self.recordingID == recording else { return }
                    self.dictation.update(text, at: Date())
                    if self.transcribedText != self.dictation.text { self.transcribedText = self.dictation.text }
                    if isFinal {
                        self.isTranscriptionFinal = true
                        self.cleanupAudioEngine()
                    }
                }
            }

            if let error = error {
                let nsError = error as NSError
                if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 216 {
                    return
                }
                // "Siri and Dictation are disabled", with no word on where.
                let description = nsError.domain == "kLSRErrorDomain" && nsError.code == 201
                    ? "Dictation is turned off on this Mac. Turn it on in System Settings → Keyboard → Dictation, then try again."
                    : "Voice recognition error: \(error.localizedDescription)"
                Task { @MainActor [weak self] in
                    guard let self, self.recordingID == recording else { return }
                    if self.transcribedText.isEmpty {
                        self.errorMessage = description
                    }
                    self.isTranscriptionFinal = true
                    self.cleanupAudioEngine()
                }
            }
        }

        observeConfigurationChanges()
        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRecording = true
        } catch {
            errorMessage = "Could not start audio recording: \(error.localizedDescription)"
            cleanupAudioEngine()
        }
    }

    func stopRecording() {
        pendingStart?.cancel()
        pendingStart = nil
        guard isRecording else { return }
        recognitionRequest?.endAudio()
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        removeTap()
        isRecording = false
        isTranscriptionFinal = true
        audioLevel = 0
    }

    private func cleanupAudioEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        removeTap()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        isRecording = false
        audioLevel = 0
    }

    /// macOS stops the engine when the input device changes (headphones
    /// plugged in or out, another microphone chosen). The recording then
    /// looked live but heard nothing, and Voice Mode waited for speech that
    /// could never arrive. Ending it keeps what was heard and says why.
    private func observeConfigurationChanges() {
        guard configurationObserver == nil else { return }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.audioConfigurationChanged()
            }
        }
    }

    private func audioConfigurationChanged() {
        guard isRecording, !audioEngine.isRunning else { return }
        stopRecording()
        if transcribedText.isEmpty {
            errorMessage = "The microphone changed. Start again to keep going."
        }
    }

    private func removeTap() {
        guard tapInstalled else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    nonisolated static func noOnDeviceRecognitionMessage(for locale: Locale) -> String {
        let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        return "This Mac can't recognise \(language) speech on-device, and LocalMind won't send your voice to Apple's servers. Turn on Dictation for \(language) in System Settings → Keyboard so macOS downloads it, then try again, or choose another dictation language in Settings → General."
    }

    // MARK: - SFSpeechRecognizerDelegate

    nonisolated func speechRecognizer(_ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if !available && self.isRecording {
                self.errorMessage = "Speech recognition became unavailable."
                self.stopRecording()
            }
        }
    }
}
