import Foundation
import NaturalLanguage

/// The book open in the Reader, and what's being asked about it.
@Observable
final class ReadingDesk {
    static let shared = ReadingDesk()

    /// To be added and opened by the window.
    enum Wanted {
        case file(URL)
        case page(URL)
        case text(title: String, text: String, source: String?)
    }

    var wanted: [Wanted] = []
    private(set) var book: ReadingBook?
    private(set) var text = "" as NSString
    private(set) var chapters: [BookText.Chapter] = []
    /// The chapter on the screen, by its place among them.
    private(set) var chapterIndex = 0
    /// Where the page should go to; a new one each time it's asked.
    private(set) var jump: (place: Int, id: UUID)?
    /// Where the reader was before looking something up elsewhere in the book.
    /// Until they go back or stay, what they see there isn't read.
    private(set) var cameFrom: Int?
    /// The first and the last letter on the screen.
    @ObservationIgnored private var seen = (first: 0, last: 0)
    private(set) var isAdding = false
    /// Being answered, as far as it's written.
    private(set) var pending: ReadingBook.Mark?
    /// "Reading part 3 of 8"
    private(set) var step: String?
    /// The question that got no answer, to be put back.
    private(set) var unanswered: ReadingBook.Mark?
    let speaker = BookSpeaker()
    var failure: String?
    /// Why each of those added together that can't be read can't.
    @ObservationIgnored private var missed: [String] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?

    var chapter: BookText.Chapter? { chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil }

    // MARK: - The shelf

    func addWanted(to dataStore: DataStore) {
        guard !isAdding, !wanted.isEmpty else { return }
        failure = nil
        missed = []
        addNext(to: dataStore)
    }

    private func addNext(to dataStore: DataStore) {
        switch wanted.removeFirst() {
        // A link saved to the desktop: its page, not the link's own code.
        case .file(let url) where WebPageImporter.address(inLinkFile: url) != nil:
            if let page = WebPageImporter.address(inLinkFile: url) { wanted.insert(.page(page), at: 0) }
            addNext(to: dataStore)
        case .page(let url):
            add(dataStore) {
                let page = try await WebPageImporter.fetch(url, marksHeadings: true)
                return (page.name, nil, page.text, url.absoluteString)
            }
        case .file(let url):
            add(dataStore) {
                let name = url.deletingPathExtension().lastPathComponent
                guard let read = await Self.read(url) else {
                    throw Unreadable(text: "LocalMind found no text in \u{201C}\(url.lastPathComponent)\u{201D}. Books with copy protection can’t be opened.")
                }
                return (read.title ?? name, read.author, read.text, url.path)
            }
        case .text(let title, let text, let source): add(dataStore) { (title, nil, text, source) }
        }
    }

    private struct Unreadable: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private func add(_ dataStore: DataStore, reading: @escaping () async throws -> (title: String, author: String?, text: String, source: String?)) {
        isAdding = true
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        Task {
            defer {
                isAdding = false
                // Opening the ones that could be read took these away.
                if !missed.isEmpty { failure = missed.joined(separator: "\n") }
                if !wanted.isEmpty { addNext(to: dataStore) }
            }
            do {
                let read = try await reading()
                let tidied = await Self.tidied(read.text.replacingOccurrences(of: DocumentPages.mark, with: "\n"))
                guard !tidied.book.text.isEmpty else { throw Unreadable(text: "There’s nothing to read in \u{201C}\(read.title)\u{201D}.") }
                // Kept from another profile, were they to change meanwhile.
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                if let source = read.source, let known = dataStore.readingBooksForActiveProfile.first(where: { $0.source == source }) {
                    try update(known, to: tidied, in: dataStore)
                    open(known, in: dataStore)
                    return
                }
                let book = ReadingBook(
                    title: read.title, author: read.author, source: read.source,
                    length: tidied.book.text.utf16.count, words: tidied.words, headings: tidied.book.headings
                )
                guard dataStore.addReadingBook(book, text: tidied.book.text) else { throw Unreadable(text: "It couldn’t be saved. Is the disk full?") }
                open(book, in: dataStore)
            } catch {
                missed.append(error.localizedDescription)
            }
        }
    }

    /// Added again after its file or page changed, the old text opened.
    private func update(_ known: ReadingBook, to new: (book: BookText.Tidied, words: Int), in dataStore: DataStore) throws {
        let old = dataStore.readingText(of: known)
        guard old != new.book.text else { return }
        // What's open is kept first, and opened again with the new text.
        if book?.id == known.id { close(in: dataStore) }
        guard let latest = dataStore.readingBooks.first(where: { $0.id == known.id }) else { return }
        let updated = latest.updated(from: old ?? "", to: new.book.text, words: new.words, headings: new.book.headings)
        guard dataStore.replaceReadingBook(updated, text: new.book.text) else {
            throw Unreadable(text: "It couldn’t be saved. Is the disk full?")
        }
    }

    @concurrent private nonisolated static func read(_ url: URL) async -> (title: String?, author: String?, text: String)? {
        if RecordingText.isRecording(url) {
            return await RecordingText.text(of: url).map { (nil, nil, $0) }
        }
        return DocumentImporter.bookText(from: url)
    }

    @concurrent private nonisolated static func tidied(_ raw: String) async -> (book: BookText.Tidied, words: Int) {
        let book = BookText.tidied(raw)
        return (book, BookText.wordCount(book.text))
    }

    // MARK: - Reading

    func open(_ wanted: ReadingBook, in dataStore: DataStore) {
        // Asked for from a new chat while it's open: an answer on its way
        // and the reading aloud were stopped.
        guard book?.id != wanted.id else { return }
        close(in: dataStore)
        guard var book = dataStore.readingBooks.first(where: { $0.id == wanted.id }) else { return }
        guard let text = dataStore.readingText(of: book) else {
            failure = "The text of \u{201C}\(book.title)\u{201D} is gone. Take it off the shelf and add it again."
            return
        }
        book.openedAt = Date()
        dataStore.saveReadingBook(book)
        self.text = text as NSString
        chapters = BookText.chapters(of: text, headings: book.headings, title: book.title)
        self.book = book
        go(to: book.place)
    }

    /// Now, rather than in a second.
    func save(in dataStore: DataStore) {
        saving?.cancel()
        if let book { dataStore.saveReadingBook(book) }
    }

    func close(in dataStore: DataStore) {
        stop()
        speaker.stop()
        save(in: dataStore)
        book = nil
        chapters = []
        jump = nil
        cameFrom = nil
        unanswered = nil
        failure = nil
    }

    func go(to place: Int) {
        chapterIndex = chapters.lastIndex { $0.range.location <= place } ?? 0
        jump = (place, UUID())
    }

    /// Shows a passage without losing the page: a word found in the last
    /// chapter made the whole book read, and answers gave its end away.
    func look(at place: Int) {
        guard let book else { return }
        if cameFrom == nil, !(seen.first..<max(seen.last, seen.first + 1)).contains(place) { cameFrom = book.place }
        go(to: place)
    }

    func goBack() {
        guard let place = cameFrom else { return }
        cameFrom = nil
        go(to: place)
    }

    func stayHere(in dataStore: DataStore) {
        cameFrom = nil
        moved(first: seen.first, last: seen.last, in: dataStore)
    }

    func turn(_ step: Int) {
        guard chapters.indices.contains(chapterIndex + step) else { return }
        begin(chapters[chapterIndex + step])
    }

    /// Turns to a chapter. Reading aloud goes on from there: it used to pull
    /// the page back to the chapter just left.
    func begin(_ chapter: BookText.Chapter) {
        go(to: chapter.range.location)
        if speaker.isPaused {
            speaker.stop()
        } else if speaker.isSpeaking {
            speaker.start(text, from: chapter.range.location)
        }
    }

    /// Turns to the chapter the word being read aloud is in, unless someone is
    /// looking something up in another one.
    func follow(_ word: NSRange?, after last: NSRange?) {
        guard let word, let chapter, !NSLocationInRange(word.location, chapter.range) else { return }
        if let last, !NSLocationInRange(last.location, chapter.range) { return }
        go(to: word.location)
    }

    func readAloud(from place: Int?) {
        guard let book else { return }
        if speaker.isSpeaking { speaker.pauseOrGoOn() } else { speaker.start(text, from: BookSpeaker.wordStart(at: place ?? (cameFrom == nil ? book.place : seen.first), in: text)) }
    }

    /// The first and the last letter on the screen.
    func moved(first: Int, last: Int, in dataStore: DataStore) {
        seen = (first, last)
        guard cameFrom == nil else { return }
        guard var book, book.place != first || last > book.reached else { return }
        book.place = first
        book.reached = max(book.reached, min(last, book.length))
        self.book = book
        saveSoon(in: dataStore)
    }

    private func saveSoon(in dataStore: DataStore) {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, let book { dataStore.saveReadingBook(book) }
        }
    }

    func words(at range: NSRange) -> String {
        guard NSMaxRange(range) <= text.length else { return "" }
        return text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func highlight(_ range: NSRange, in dataStore: DataStore) {
        guard var book, range.length > 0 else { return }
        // Again takes it away.
        if let known = book.marks.first(where: { $0.kind == .highlight && $0.range == range }) {
            remove(known, in: dataStore)
            return
        }
        book.marks.append(.init(kind: .highlight, start: range.location, length: range.length, quote: words(at: range)))
        self.book = book
        dataStore.saveReadingBook(book)
    }

    func remove(_ mark: ReadingBook.Mark, in dataStore: DataStore) {
        guard var book else { return }
        book.marks.removeAll { $0.id == mark.id }
        self.book = book
        dataStore.saveReadingBook(book)
    }

    // MARK: - Asking

    func stop() {
        asking?.cancel()
        asking = nil
        pending = nil
        step = nil
    }

    /// Stopped by hand, or for something else asked: a question goes back to
    /// where it was typed.
    func putBack() {
        let left = pending
        stop()
        unanswered = left
    }

    /// As far as they've read, for a question that mustn't give the rest
    /// away.
    private var readSoFar: String {
        guard let book else { return "" }
        return text.substring(to: min(book.reached, text.length))
    }

    func explain(_ range: NSRange, dataStore: DataStore, aiManager: AIServiceManager) {
        guard let book else { return }
        let passage = words(at: range)
        let from = max(0, range.location - 1_200)
        // A chapter selected whole was put in twice, more than a model takes.
        let to = min(text.length, range.location + min(range.length, 4_000) + 600)
        let around = words(at: text.rangeOfComposedCharacterSequences(for: NSRange(location: from, length: to - from)))
        start(.init(kind: .explained, start: range.location, length: range.length, quote: passage), dataStore: dataStore, aiManager: aiManager) { write in
            try await write(BookQuestion.instructions, BookQuestion.explain(String(passage.prefix(4_000)), in: around, of: book.title), "")
        }
    }

    func translate(_ range: NSRange, dataStore: DataStore, aiManager: AIServiceManager) {
        let passage = words(at: range)
        let home = Translating.home(preferred: Locale.preferredLanguages)
        let language = NLLanguageRecognizer.dominantLanguage(for: passage)?.rawValue
        let target = Translating.target(chosen: home, detected: language, recent: [], home: home)
        start(.init(kind: .translated, start: range.location, length: range.length, quote: passage), dataStore: dataStore, aiManager: aiManager) { write in
            // Only the beginning of a long passage was translated.
            var done = ""
            for part in await Self.partsToTranslate(passage, window: aiManager.contextWindow) {
                let around = Translating.surroundings(of: part)
                done += around.before
                guard around.before.count < part.count else { continue }
                let reply = try await write(
                    Translating.instructions(tone: .asIs), Translating.prompt(part: part, into: target, after: Translating.context(from: done)), done
                )
                let translation = Translating.read(reply)
                // With a hole in it, it isn't one.
                guard !translation.isEmpty else { return "" }
                done += translation + around.after
            }
            return done.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @concurrent private nonisolated static func partsToTranslate(_ passage: String, window: Int) async -> [String] {
        WholeReading.parts(of: passage, tokens: Translating.partTokens(window: window), estimate: TokenEstimator.estimate)
    }

    func ask(_ question: String, about range: NSRange?, isSoFar: Bool, dataStore: DataStore, aiManager: AIServiceManager) {
        guard let book else { return }
        let passage = range.map(words(at:)) ?? ""
        let known = isSoFar ? readSoFar : text as String
        let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 24_000))
        let place = range?.location ?? book.place
        start(
            .init(kind: .asked, start: place, length: range?.length ?? 0, quote: passage, question: question), dataStore: dataStore, aiManager: aiManager
        ) { write in
            let excerpts = await Self.excerpts(for: question + " " + passage.prefix(300), in: known, limit: limit)
            return try await write(BookQuestion.instructions, BookQuestion.ask(
                question, about: book.title, excerpts: excerpts, passage: String(passage.prefix(4_000)), isSoFar: isSoFar && book.progress < 1
            ), "")
        }
    }

    @concurrent private nonisolated static func excerpts(for question: String, in text: String, limit: Int) async -> String {
        BookQuestion.excerpts(for: question, in: text, limit: limit)
    }

    /// Sums up what's been read, chapter by chapter; those summed up before
    /// aren't read again.
    func catchUp(dataStore: DataStore, aiManager: AIServiceManager) {
        guard let book else { return }
        let parts = chapters.filter { $0.range.location < book.reached }
        let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 24_000))
        start(.init(kind: .recap, start: book.reached, length: 0), dataStore: dataStore, aiManager: aiManager) { [weak self] write in
            guard let self else { return "" }
            var recaps: [String] = []
            for (index, part) in parts.enumerated() {
                let isWhole = part.end <= book.reached
                if isWhole, let known = self.book?.recaps[part.id] {
                    recaps.append(known)
                    continue
                }
                if parts.count > 1 { step = "Reading part \(index + 1) of \(parts.count)…" }
                let words = words(at: NSRange(location: part.range.location, length: min(part.end, book.reached) - part.range.location))
                let recap = try await write(BookQuestion.instructions, BookQuestion.recap(
                    chapter: StudyCards.sample(of: words, limit: limit), titled: part.title, of: book.title
                ), "")
                recaps.append("\(part.title): \(recap)")
                if isWhole, self.book?.id == book.id {
                    self.book?.recaps[part.id] = recaps[recaps.count - 1]
                    if let saved = self.book { dataStore.saveReadingBook(saved) }
                }
                if parts.count == 1 { return recap }
            }
            step = nil
            return try await write(BookQuestion.instructions, BookQuestion.soFar(Self.fitting(recaps, limit: limit), of: book.title), "")
        }
    }

    /// The later ones whole, and the first sentences of the earlier.
    private static func fitting(_ recaps: [String], limit: Int) -> [String] {
        guard recaps.reduce(0, { $0 + $1.count }) > limit else { return recaps }
        let each = max(120, limit / 2 / recaps.count)
        var room = limit / 2
        var kept: [String] = []
        for recap in recaps.reversed() {
            let isWhole = recap.count <= room
            kept.append(isWhole ? recap : String(recap.prefix(each)) + "…")
            room -= isWhole ? recap.count : 0
        }
        return kept.reversed()
    }

    /// `before` is what's written already, shown with what comes.
    private typealias Write = (_ instructions: String, _ prompt: String, _ before: String) async throws -> String

    private func start(_ mark: ReadingBook.Mark, dataStore: DataStore, aiManager: AIServiceManager, working: @escaping (Write) async throws -> String) {
        putBack()
        failure = nil
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            unanswered = mark
            return
        }
        pending = mark
        let write: Write = { [weak self] instructions, prompt, before in
            var reply = ""
            _ = try await aiManager.streamChatWithTools(
                service: service, messages: [ChatMessage(role: .user, content: prompt)], systemPrompt: instructions,
                modelOverride: nil, parameters: aiManager.writingParameters(temperature: 0.3), tools: nil,
                shouldContinue: { !Task.isCancelled },
                onDelta: {
                    reply += $0
                    if self?.pending?.id == mark.id { self?.pending?.answer = before + reply.strippingThinkBlocks }
                }
            )
            try Task.checkCancellation()
            return reply.strippingThinkBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        asking = Task {
            do {
                var done = mark
                done.answer = try await working(write)
                guard !Task.isCancelled, pending?.id == mark.id, var book else { return }
                guard !done.answer.isEmpty else { throw Unreadable(text: "The model didn’t answer. Try again.") }
                done.createdAt = Date()
                book.marks.append(done)
                self.book = book
                dataStore.saveReadingBook(book)
            } catch {
                guard !Task.isCancelled, pending?.id == mark.id else { return }
                failure = error.localizedDescription
                unanswered = mark
            }
            pending = nil
            step = nil
        }
    }
}
