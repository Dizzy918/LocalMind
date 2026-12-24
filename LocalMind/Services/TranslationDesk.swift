import Foundation
import NaturalLanguage

/// The text in the Translate window and its translation. Goes on with the
/// window closed, and has both when it's opened again.
@Observable
final class TranslationDesk {
    static let shared = TranslationDesk()

    var source = "" {
        didSet { if source != oldValue { sourceChanged() } }
    }
    /// Can be corrected by hand.
    var result = ""
    private(set) var detected: String?
    private(set) var place: (part: Int, count: Int)?
    private(set) var isTranslating = false
    /// What's being read, and how far, for a file.
    private(set) var reading: (name: String, progress: Double?)?
    private(set) var failure: String?
    private(set) var target: String
    var tone: Translating.Tone {
        didSet { UserDefaults.standard.set(tone.rawValue, forKey: Self.toneKey) }
    }

    /// What `result` was made of.
    @ObservationIgnored private var translated: (source: String, target: String, tone: Translating.Tone)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var readingTask: Task<Void, Never>?

    private static let targetsKey = "translationTargets", toneKey = "translationTone"
    /// Longer than this, translating waits to be asked for.
    static let shortText = 1_500

    private init() {
        let home = Translating.home(preferred: Locale.preferredLanguages)
        target = UserDefaults.standard.stringArray(forKey: Self.targetsKey)?.first ?? home
        tone = UserDefaults.standard.string(forKey: Self.toneKey).flatMap(Translating.Tone.init) ?? .asIs
    }

    var isEmpty: Bool { source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Whether what's shown isn't the translation of what's asked.
    var isStale: Bool {
        guard !isEmpty else { return false }
        guard let translated else { return true }
        return translated.source != source || translated.target != target || translated.tone != tone
    }

    /// Languages translated into before, the last first.
    var recent: [String] { UserDefaults.standard.stringArray(forKey: Self.targetsKey) ?? [] }

    func choose(_ code: String) {
        target = code
        remember(code)
    }

    private func remember(_ code: String) {
        UserDefaults.standard.set(Array(([code] + recent.filter { $0 != code }).prefix(4)), forKey: Self.targetsKey)
    }

    private func sourceChanged() {
        if isTranslating { stop() }
        failure = nil
        guard !isEmpty else {
            detected = nil
            result = ""
            translated = nil
            return
        }
        let before = detected
        detected = Self.language(of: source)
        // Not again while it's written: another language can be chosen.
        if detected != before { target = Translating.target(chosen: target, detected: detected, recent: recent, home: Translating.home(preferred: Locale.preferredLanguages)) }
    }

    private static func language(of text: String) -> String? {
        let start = String(text.prefix(2_000))
        guard start.filter(\.isLetter).count >= 8 || start.unicodeScalars.contains(where: { $0.value > 0x2E80 }) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(start)
        return recognizer.dominantLanguage.flatMap { $0 == .undetermined ? nil : $0.rawValue }
    }

    /// The translation as the text, to go back the other way.
    func swap() {
        guard let detected, !isTranslating else { return }
        let into = Translating.languages.first { $0 == detected } ?? Translating.languages.first { Translating.base($0) == Translating.base(detected) }
        guard let into else { return }
        let back = result
        choose(into)
        source = back
        target = into
        if back.isEmpty { return }
        result = ""
    }

    /// Reads a file's text, a scan or a recording included.
    func open(_ url: URL, then: @escaping () -> Void) {
        readingTask?.cancel()
        failure = nil
        reading = (url.lastPathComponent, nil)
        readingTask = Task {
            let text = await DocumentImporter.extractTextInBackground(from: url) { fraction in
                Task { @MainActor in
                    if self.reading?.name == url.lastPathComponent { self.reading?.progress = fraction }
                }
            }
            guard !Task.isCancelled else { return }
            reading = nil
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failure = "There’s no text to read in \u{201C}\(url.lastPathComponent)\u{201D}."
                return
            }
            source = text
            then()
        }
    }

    func stopReading() {
        readingTask?.cancel()
        reading = nil
    }

    func stop() {
        task?.cancel()
        task = nil
        isTranslating = false
        place = nil
    }

    func translate(with aiManager: AIServiceManager) {
        guard !isEmpty else { return }
        stop()
        failure = nil
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        let source = source, target = target, tone = tone
        remember(target)
        isTranslating = true
        result = ""
        translated = (source, target, tone)
        task = Task {
            let window = aiManager.contextWindow
            var parameters = aiManager.parameters(temperature: 0.2)
            parameters.thinksFirst = false
            let size = Translating.partTokens(window: window)
            let parts = await Task.detached(priority: .userInitiated) {
                WholeReading.parts(of: source, tokens: size, estimate: TokenEstimator.estimate)
            }.value
            guard !Task.isCancelled else { return }
            var done = ""
            do {
                for (index, part) in parts.enumerated() {
                    let around = Translating.surroundings(of: part)
                    if around.before.count == part.count {
                        done += part
                        continue
                    }
                    if parts.count > 1 { place = (index + 1, parts.count) }
                    done += around.before
                    var reply = ""
                    _ = try await aiManager.streamChatWithTools(
                        service: service,
                        messages: [ChatMessage(role: .user, content: Translating.prompt(
                            part: part, into: target, after: Translating.context(from: done)
                        ))],
                        systemPrompt: Translating.instructions(tone: tone),
                        modelOverride: nil, parameters: parameters, tools: nil,
                        shouldContinue: { !Task.isCancelled },
                        onDelta: {
                            guard !Task.isCancelled else { return }
                            reply += $0
                            result = done + Translating.read(reply)
                        }
                    )
                    try Task.checkCancellation()
                    let translation = Translating.read(reply)
                    guard !translation.isEmpty else {
                        failure = "The model didn’t translate \(parts.count > 1 ? "part \(index + 1)" : "it"). Try again, or choose a larger model."
                        break
                    }
                    done += translation + around.after
                    result = done
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            isTranslating = false
            place = nil
            // Asked for again, it starts over.
            if failure != nil { translated = nil }
        }
    }
}
