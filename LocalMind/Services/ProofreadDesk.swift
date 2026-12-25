import AppKit
import NaturalLanguage

/// The text in the Proofread window and what a model would change in it.
@Observable
final class ProofreadDesk {
    static let shared = ProofreadDesk()

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            failure = nil
            if let before = isApplying ? nil : history.lastIndex(where: { $0.text == text }) {
                // Taken back with ⌘Z: they can be chosen again.
                edits = history[before].edits
                history.removeSubrange(before...)
            } else if !isApplying {
                edits = Proofreading.moved(edits, from: oldValue, to: text)
            }
            if text.isEmpty { checked = nil }
            if !edits.contains(where: { $0.id == selected }) { selected = nil }
        }
    }
    private(set) var edits: [Proofreading.Edit] = []
    /// The one looked at, in the text and beside it.
    var selected: UUID?
    var mode: TextRewrite {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    private(set) var isChecking = false
    private(set) var place: (part: Int, count: Int)?
    private(set) var reading: String?
    private(set) var failure: String?
    /// What was last looked for, and how many changes there were.
    private(set) var checked: (mode: TextRewrite, found: Int)?
    /// Why a change is better; empty while the model is asked.
    private(set) var reasons: [UUID: String] = [:]

    /// What the text checked last is spelled in; nil for English.
    @ObservationIgnored private var language: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var isApplying = false
    /// The text and its changes before each one that was applied.
    @ObservationIgnored private var history: [(text: String, edits: [Proofreading.Edit])] = []
    private static let modeKey = "proofreadMode"

    private init() {
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(TextRewrite.init) ?? .correct
    }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func begin(with text: String) {
        stop()
        edits = []
        history = []
        checked = nil
        self.text = text
    }

    // MARK: - Looking it through

    func check(with aiManager: AIServiceManager) {
        guard !isEmpty else { return }
        stop()
        failure = nil
        edits = []
        history = []
        reasons = [:]
        selected = nil
        checked = nil
        isChecking = true
        let text = text, mode = mode
        language = Self.spellingLanguage(of: text)
        task = Task {
            let size = Translating.partTokens(window: aiManager.contextWindow)
            let parts = await Task.detached(priority: .userInitiated) {
                WholeReading.parts(of: text, tokens: size, estimate: TokenEstimator.estimate)
            }.value
            var offset = 0, found = 0, strange = 0
            do {
                for (index, part) in parts.enumerated() {
                    try Task.checkCancellation()
                    defer { offset += part.utf16.count }
                    guard part.contains(where: \.isLetter) else { continue }
                    if parts.count > 1 { place = (index + 1, parts.count) }
                    let new = try await aiManager.rewrite(part, as: mode)
                    try Task.checkCancellation()
                    guard mode != .correct || Proofreading.isCorrection(new, of: part) else {
                        strange += 1
                        continue
                    }
                    let start = offset
                    let changes = await Task.detached(priority: .userInitiated) {
                        Proofreading.edits(from: part, to: new, at: start, isRewrite: mode != .correct)
                    }.value
                    try Task.checkCancellation()
                    found += changes.count
                    edits += changes
                }
                if strange > 0 {
                    failure = parts.count == 1
                        ? "The model sent back another text instead of corrections. Try again, or choose a larger model."
                        : "For \(strange) of \(parts.count) parts, the model sent back another text instead of corrections."
                }
                if strange < parts.count { checked = (mode, found) }
            } catch {
                // Stopped, or asked for again.
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            isChecking = false
            place = nil
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isChecking = false
        place = nil
    }

    // MARK: - Taking and leaving them

    func apply(_ edit: Proofreading.Edit) {
        guard !isChecking, let edit = edits.first(where: { $0.id == edit.id }) else { return }
        let next = edits.first { $0.range.location > edit.range.location }?.id
        history.append((text, edits))
        isApplying = true
        edits = Proofreading.remaining(edits, after: edit)
        text = Proofreading.applying(edit, to: text)
        isApplying = false
        selected = next
    }

    func applyAll() {
        guard !isChecking else { return }
        var text = text
        for edit in edits.reversed() { text = Proofreading.applying(edit, to: text) }
        history.append((self.text, edits))
        isApplying = true
        edits = []
        self.text = text
        isApplying = false
        selected = nil
    }

    func dismiss(_ edit: Proofreading.Edit) {
        let next = edits.first { $0.range.location > edit.range.location }?.id
        edits.removeAll { $0.id == edit.id }
        selected = next
    }

    func explain(_ edit: Proofreading.Edit, with aiManager: AIServiceManager) {
        guard reasons[edit.id] == nil else { return }
        reasons[edit.id] = ""
        let question = Proofreading.question(about: edit, in: text)
        Task {
            var parameters = aiManager.parameters(temperature: 0.2)
            parameters.thinksFirst = false
            do {
                guard let service = aiManager.currentService else { throw ChatGenerationService.AutomationError.noBackend }
                let answer = try await aiManager.streamChatWithTools(
                    service: service, messages: [ChatMessage(role: .user, content: question)],
                    systemPrompt: "You are an editor who explains corrections in plain words.",
                    modelOverride: nil, parameters: parameters, tools: nil, shouldContinue: { true }, onDelta: { _ in }
                )
                let reason = answer.text.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
                reasons[edit.id] = reason.isEmpty ? "The model gave no reason." : reason
            } catch {
                reasons[edit.id] = nil
                failure = error.localizedDescription
            }
        }
    }

    static func kind(of edit: Proofreading.Edit) -> Proofreading.Kind { kind(of: edit, in: shared.language) }

    static func kind(of edit: Proofreading.Edit, in language: String?) -> Proofreading.Kind {
        Proofreading.kind(of: edit) { word in
            // By itself, a word that's not in English passed as right: every
            // misspelling in Bulgarian was called grammar.
            let place = language.map {
                NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: $0, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            } ?? NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0)
            return place.location == NSNotFound
        }
    }

    /// The language `text` is in, if the Mac can spell in it.
    static func spellingLanguage(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        // A few words of Bulgarian could as well be Macedonian.
        recognizer.languageHints = Dictionary(
            Locale.preferredLanguages.map { (NLLanguage(Translating.base($0)), 0.5) }, uniquingKeysWith: { first, _ in first }
        )
        recognizer.processString(String(text.prefix(2_000)))
        guard let code = recognizer.dominantLanguage?.rawValue, code != "en" else { return nil }
        let available = NSSpellChecker.shared.availableLanguages
        var likely = recognizer.languageHypotheses(withMaximum: 5).filter { $0.value > 0.01 }.sorted { $0.value > $1.value }
            .compactMap { guess in available.first { $0 == guess.key.rawValue || $0.hasPrefix(guess.key.rawValue + "_") } }
        // The recognizer was so sure of Russian that Bulgarian wasn't even
        // among its guesses.
        if text.unicodeScalars.contains(where: { (0x410...0x44F).contains($0.value) }) {
            likely += available.filter { ["bg", "ru", "uk"].contains(String($0.prefix(2))) && !likely.contains($0) }
        }
        // Bulgarian can be on the list with no dictionary behind it, which
        // finds nothing wrong with anything.
        likely.removeAll { ["bg", "ru", "uk"].contains(String($0.prefix(2))) && !isUnknown("жшщъфц", in: $0) }
        guard likely.count > 1 else { return likely.first }
        // On a Mac set to English a sentence of Bulgarian was taken for
        // Russian, and each of its words for a misspelling. Its own dictionary
        // knows the most of them.
        let words = text.prefix(600).split { !$0.isLetter }.filter { $0.count > 1 }.prefix(40).map(String.init)
        let best = likely.map { language in (language, words.count { isUnknown($0, in: language) }) }.min { $0.1 < $1.1 }
        // Bulgarian by the dictionary of Russian would be all mistakes.
        guard let best, best.1 * 2 <= words.count else { return nil }
        return best.0
    }

    private static func isUnknown(_ word: String, in language: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location != NSNotFound
    }

    // MARK: - Files

    func open(_ url: URL, then: @escaping () -> Void) {
        readingTask?.cancel()
        failure = nil
        reading = url.lastPathComponent
        readingTask = Task {
            let text = await DocumentImporter.extractTextInBackground(from: url)
            guard !Task.isCancelled else { return }
            reading = nil
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failure = "There’s no text to read in \u{201C}\(url.lastPathComponent)\u{201D}."
                return
            }
            begin(with: text)
            then()
        }
    }

    func stopReading() {
        readingTask?.cancel()
        reading = nil
    }
}
