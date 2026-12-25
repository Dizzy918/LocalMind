import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    /// File → Study…; the note's object is a `StudyDeck.ID` to open, if any.
    /// With `userInfo` it was chosen, rather than just made.
    static let showStudy = Notification.Name("LocalMind.showStudy")
}

/// Has the model make a deck, and goes on with the window closed.
@Observable
final class StudyMaker {
    static let shared = StudyMaker()

    /// What the cards being made are about.
    private(set) var making: String?
    private(set) var madeCount = 0
    var failure: String?
    /// The deck more cards are being made for, or were to be.
    private(set) var deckID: UUID?
    /// Asks for the same once more.
    private(set) var again: (() -> Void)?
    private var task: Task<Void, Never>?

    /// Cards about `title`, from `text` where there is one. With `deck`,
    /// they're put with those it has.
    func make(_ title: String, from text: String?, count: Int = 12, addingTo deck: StudyDeck? = nil, dataStore: DataStore, aiManager: AIServiceManager) {
        guard making == nil else { return }
        deckID = deck?.id
        again = { [weak self] in
            // With the cards it has by then.
            let now = deck.flatMap { deck in dataStore.studyDecks.first { $0.id == deck.id } }
            self?.make(title, from: text, count: count, addingTo: now, dataStore: dataStore, aiManager: aiManager)
        }
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        making = title
        madeCount = 0
        failure = nil
        // Kept from another profile, were they to change meanwhile.
        let profile = UserDefaults.standard.string(forKey: "activeProfileID")
        task = Task {
            defer { making = nil }
            // About half the window for the text, at some three characters a
            // token, so there's room for the cards.
            let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 40_000))
            let source = text.map { StudyCards.sample(of: $0, limit: limit) }
            var reply = ""
            /// Whether there was anything new in them.
            func keep(_ cards: [StudyCard]) -> Bool {
                guard let deck else {
                    let deck = StudyDeck(title: title, cards: cards, source: source)
                    dataStore.saveDeck(deck)
                    NotificationCenter.default.post(name: .showStudy, object: deck.id)
                    return true
                }
                // As it is by now: cards may have been answered meanwhile.
                guard var now = dataStore.studyDecks.first(where: { $0.id == deck.id }) else { return true }
                let new = now.new(cards)
                now.cards += new
                if !new.isEmpty { dataStore.saveDeck(now) }
                return !new.isEmpty
            }
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: StudyCards.prompt(
                        topic: title, text: source, count: count, known: deck?.cards.map(\.front) ?? [],
                        language: WritingLanguage.name(of: source ?? title)
                    ))],
                    systemPrompt: StudyCards.instructions,
                    modelOverride: nil,
                    parameters: aiManager.writingParameters(temperature: 0.4),
                    tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        // Counted at the end of a line, not at each word.
                        if $0.contains("\n") { madeCount = StudyCards.read(reply).count }
                    }
                )
                try Task.checkCancellation()
                let cards = StudyCards.read(await aiManager.withoutStrayWords(reply, source: text ?? title))
                guard !Task.isCancelled, profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                guard !cards.isEmpty else {
                    failure = "The model didn't make any cards. Try again, or choose a larger model."
                    return
                }
                if !keep(cards) { failure = "The model only made cards that are here already. Try again, or add your own." }
            } catch {
                // Enough of them to study aren't thrown away.
                let whole = StudyCards.whole(in: reply)
                let isKept = whole.count > 2 && profile == UserDefaults.standard.string(forKey: "activeProfileID") && keep(whole)
                if !Task.isCancelled {
                    failure = (isKept ? "Only \(whole.count) cards were made. " : "") + error.localizedDescription
                }
            }
        }
    }

    func stop() { task?.cancel() }
}

struct StudyCommandReceiver: ViewModifier {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    @State private var isShown = false
    @State private var deckID: UUID?
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .environment(\.makeFlashcards) { title, text in
                StudyMaker.shared.make(title, from: text, dataStore: dataStore, aiManager: aiManager)
                deckID = nil
                isShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showStudy)) { note in
                let wanted = note.object as? UUID
                // A deck just made shows itself only where Study is open.
                guard wanted == nil || note.userInfo != nil ? controlActiveState == .key : isShown else { return }
                deckID = wanted
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                StudyView(dataStore: dataStore, aiManager: aiManager, deckID: $deckID) { isShown = false }
            }
    }
}

extension EnvironmentValues {
    /// Makes flashcards of a text and shows them.
    @Entry var makeFlashcards: ((_ title: String, _ text: String) -> Void)?
}

/// Flashcards and quizzes made by the model from a topic, a document or an
/// answer, asked again over the days until they're known.
struct StudyView: View {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    @Binding var deckID: UUID?
    let close: () -> Void

    private enum Mode { case cards, quiz }
    @State private var mode: Mode?
    @State private var topic = ""
    @State private var listFailure: String?
    @AppStorage("studyCardCount") private var count = 12
    @State private var deckPendingDeletion: StudyDeck?

    private var maker: StudyMaker { .shared }
    private var deck: StudyDeck? { dataStore.decksForActiveProfile.first { $0.id == deckID } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            Group {
                if let deck, mode == .cards {
                    CardsSession(deck: deck, dataStore: dataStore) { mode = nil }
                } else if let deck, mode == .quiz {
                    QuizSession(deck: deck, dataStore: dataStore) { mode = nil }
                } else if let deck {
                    DeckPage(deck: deck, dataStore: dataStore, aiManager: aiManager, study: { mode = .cards }, quiz: { mode = .quiz })
                } else {
                    decks
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 560)
        .background(AppTheme.Colors.backgroundPrimary)
        .onChange(of: deckID) { _, _ in mode = nil }
        .confirmationDialog(
            "Delete \u{201C}\(deckPendingDeletion?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { deckPendingDeletion != nil }, set: { if !$0 { deckPendingDeletion = nil } }),
            presenting: deckPendingDeletion
        ) { deck in
            Button("Delete", role: .destructive) { dataStore.deleteDeck(deck) }
        } message: { deck in
            Text("Its \(deck.cards.count) cards and how well you know them are gone for good.")
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if deckID != nil {
                HoverIconButton(systemName: "chevron.left", size: 14, helpText: mode == nil ? "All decks" : "Back to the deck") {
                    if mode != nil { mode = nil } else { deckID = nil }
                }
            }
            Group {
                if let deck, mode == nil {
                    TextField("Title", text: Binding { deck.title } set: { new in
                        guard var changed = dataStore.studyDecks.first(where: { $0.id == deck.id }), changed.title != new else { return }
                        changed.title = new
                        dataStore.saveDeck(changed)
                    })
                    .textFieldStyle(.plain)
                } else {
                    Text(deck?.title ?? "Study").lineLimit(1)
                }
            }
            .font(AppTheme.Typography.title)
            .foregroundStyle(AppTheme.Colors.textPrimary)
            Spacer()
            Button("Done", action: close).keyboardShortcut(.cancelAction)
        }
        .padding(AppTheme.Spacing.lg)
    }

    private var decks: some View {
        let decks = dataStore.decksForActiveProfile
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Make cards about…", text: $topic, prompt: Text("Make cards about… (the French Revolution, Spanish verbs)"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(make)
                Picker("Cards", selection: $count) {
                    ForEach([8, 12, 20, 30], id: \.self) { Text("\($0) cards").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button("Make Cards", action: make)
                    .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || maker.making != nil)
            }
            StudyMakerRows()
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Have cards already?").foregroundStyle(AppTheme.Colors.textTertiary)
                Button("Open a List…", action: openList)
                    .help("A list saved from Anki or Quizlet, or a table with two columns")
                Button("Paste") { add(StudyCards.copied(), named: "My Cards", else: StudyCards.nothingCopied) }
                    .help("Lines like \u{201C}la abeja - the bee\u{201D}, or two columns of a spreadsheet")
                if let listFailure {
                    Text(listFailure).foregroundStyle(AppTheme.Colors.statusWarning)
                }
            }
            .buttonStyle(.link)
            .font(AppTheme.Typography.caption)
            if decks.isEmpty {
                ContentUnavailableView(
                    "Learn it for good", systemImage: "rectangle.on.rectangle.angled",
                    description: Text("Name a topic above, or choose Make Flashcards in an answer's More menu or a document's. Each card comes back just before you'd forget it.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: AppTheme.Spacing.md), GridItem(.flexible())], spacing: AppTheme.Spacing.md) {
                        ForEach(decks) { deck in
                            DeckTile(deck: deck) { deckID = deck.id }
                                .contextMenu { Button("Delete…", role: .destructive) { deckPendingDeletion = deck } }
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func openList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, .tabSeparatedText]
        panel.message = "Choose a list of cards: questions and answers in two columns."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = (try? Data(contentsOf: url)).flatMap { DocumentImporter.decodeText($0) } ?? ""
        add(StudyCards.list(text), named: url.deletingPathExtension().lastPathComponent, else: "No cards were found in \u{201C}\(url.lastPathComponent)\u{201D}.")
    }

    private func add(_ cards: [StudyCard], named title: String, else problem: String) {
        listFailure = cards.isEmpty ? problem : nil
        guard !cards.isEmpty else { return }
        let deck = StudyDeck(title: title, cards: cards)
        dataStore.saveDeck(deck)
        deckID = deck.id
    }

    private func make() {
        let asked = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, maker.making == nil else { return }
        topic = ""
        maker.make(asked, from: nil, count: count, dataStore: dataStore, aiManager: aiManager)
    }
}

private extension StudyCards {
    /// Those on the clipboard.
    @MainActor static func copied() -> [StudyCard] { list(NSPasteboard.general.string(forType: .string) ?? "") }
    static let nothingCopied = "There are no new cards in what you copied. Copy lines with a question, a tab or a dash, and an answer."
}

/// The cards being made, or why there are none.
private struct StudyMakerRows: View {
    private var maker: StudyMaker { .shared }

    var body: some View {
        if let making = maker.making {
            MakingRow(text: maker.madeCount == 0 ? "Making cards about \u{201C}\(making)\u{201D}…" : "\(maker.madeCount) card\(maker.madeCount == 1 ? "" : "s") so far…") { maker.stop() }
        }
        if let failure = maker.failure { NotMadeRow(failure: failure, tryAgain: maker.again) }
    }
}

private struct DeckTile: View {
    let deck: StudyDeck
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        let due = deck.due().count
        Button(action: open) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(deck.title)
                    .font(AppTheme.Typography.headline)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                KnownBar(deck: deck)
                HStack {
                    Text("\(deck.cards.count) cards")
                    Spacer()
                    Text(due == 0 ? "Nothing due" : "\(due) due")
                        .foregroundStyle(due == 0 ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary)
                }
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                    .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary)
                    .overlay { RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge).stroke(AppTheme.Colors.border, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(deck.title), \(deck.cards.count) cards, \(due) due")
    }
}

/// How much of a deck is known by heart.
private struct KnownBar: View {
    let deck: StudyDeck

    var body: some View {
        ProgressView(value: Double(deck.knownCount), total: Double(max(deck.cards.count, 1)))
            .tint(AppTheme.Colors.accentGreen)
            .help("\(deck.knownCount) of \(deck.cards.count) known well")
            .accessibilityLabel("Known well")
            .accessibilityValue("\(deck.knownCount) of \(deck.cards.count)")
    }
}

/// A deck's cards, to look through, correct and start from.
private struct DeckPage: View {
    let deck: StudyDeck
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let study: () -> Void
    let quiz: () -> Void

    @State private var failure: String?
    @Environment(\.undoManager) private var undoManager
    private var maker: StudyMaker { .shared }

    var body: some View {
        let due = deck.due().count
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.md) {
                Button(due == 0 ? "Go Through All" : "Study \(due) Card\(due == 1 ? "" : "s")", action: study)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(deck.cards.allSatisfy(\.isBlank))
                Button("Take a Quiz", action: quiz)
                    .disabled(Set(deck.cards.filter { !$0.isBlank }.map(\.back)).count < 2)
                Menu("More") {
                    Button("Make More Cards") {
                        maker.make(deck.title, from: deck.source, count: 8, addingTo: deck, dataStore: dataStore, aiManager: aiManager)
                    }
                    .disabled(maker.making != nil)
                    Button("Add Copied Cards") {
                        let found = deck.new(StudyCards.copied())
                        failure = found.isEmpty ? StudyCards.nothingCopied : nil
                        change { $0.cards += $0.new(found) }
                    }
                    Divider()
                    Toggle("Ask the Other Way Round", isOn: Binding { deck.isReversed == true } set: { new in change { $0.isReversed = new } })
                    Toggle("Type the Answers", isOn: Binding { deck.isTyped == true } set: { new in change { $0.isTyped = new } })
                    Divider()
                    Button("Save for Anki…", action: save).disabled(deck.cards.allSatisfy(\.isBlank))
                }
                .fixedSize()
                Spacer()
                KnownBar(deck: deck).frame(width: 140)
            }
            .controlSize(.large)
            .padding(AppTheme.Spacing.lg)
            if maker.deckID == deck.id, maker.making != nil || maker.failure != nil {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) { StudyMakerRows() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.bottom, AppTheme.Spacing.sm)
            }
            List {
                ForEach(deck.cards) { card in
                    HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                        field("Question", text: binding(card, \.front)).fontWeight(.medium)
                        field("Answer", text: binding(card, \.back))
                        HoverIconButton(systemName: "minus.circle", size: 12, helpText: "Remove this card (⌘Z brings it back)") {
                            Self.setCard(card, at: nil, in: deck.id, of: dataStore, undo: undoManager)
                            undoManager?.setActionName("Remove Card")
                        }
                    }
                }
                Button("Add a Card", systemImage: "plus") {
                    change { $0.cards.append(StudyCard(front: "", back: "")) }
                }
                .buttonStyle(.roomy)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            }
            .scrollContentBackground(.hidden)
        }
        .alert("That Didn’t Work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Changes the deck as it is now, not as it was when this was drawn.
    private func change(_ edit: (inout StudyDeck) -> Void) {
        guard let current = dataStore.studyDecks.first(where: { $0.id == deck.id }) else { return }
        var changed = current
        edit(&changed)
        if changed != current { dataStore.saveDeck(changed) }
    }

    /// Takes the card out, and undone puts it back where it was.
    private static func setCard(_ card: StudyCard, at place: Int?, in deck: UUID, of store: DataStore, undo: UndoManager?) {
        guard var changed = store.studyDecks.first(where: { $0.id == deck }) else { return }
        let was = changed.cards.firstIndex { $0.id == card.id }
        let card = was.map { changed.cards[$0] } ?? card
        changed.cards.removeAll { $0.id == card.id }
        if let place { changed.cards.insert(card, at: min(place, changed.cards.count)) }
        store.saveDeck(changed)
        undo?.registerUndo(withTarget: store) { store in
            MainActor.assumeIsolated { setCard(card, at: was, in: deck, of: store, undo: undo) }
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: deck.title)).txt"
        panel.message = "In Anki, choose File → Import and pick this file."
        let text = deck.ankiText
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func field(_ name: String, text: Binding<String>) -> some View {
        TextField(name, text: text, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binding(_ card: StudyCard, _ part: WritableKeyPath<StudyCard, String>) -> Binding<String> {
        Binding {
            deck.cards.first { $0.id == card.id }?[keyPath: part] ?? ""
        } set: { new in
            change { deck in
                if let index = deck.cards.firstIndex(where: { $0.id == card.id }) { deck.cards[index][keyPath: part] = new }
            }
        }
    }
}

/// One card after another: the question, then its answer, then how it went.
private struct CardsSession: View {
    let deck: StudyDeck
    let dataStore: DataStore
    let finish: () -> Void

    /// The cards still to come, by ID; one not known goes to the end.
    @State private var queue: [UUID] = []
    @State private var total = 0
    @State private var isTurned = false
    /// The card answered last as it was, and what was to come: the wrong key
    /// is soon pressed, and put a card off for weeks.
    @State private var last: (card: StudyCard, queue: [UUID])?
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        if let id = queue.first, let card = deck.cards.first(where: { $0.id == id }) {
            VStack(spacing: AppTheme.Spacing.xl) {
                HStack(spacing: AppTheme.Spacing.md) {
                    ProgressView(value: Double(max(total - queue.count, 0)), total: Double(max(total, 1)))
                        .accessibilityLabel("\(queue.count) left")
                    HoverIconButton(systemName: "arrow.uturn.backward", size: 13, helpText: "Take back the last answer (⌘Z)", action: takeBack)
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(last == nil)
                        .opacity(last == nil ? 0.4 : 1)
                }
                Button(action: turn) { face(of: card) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isTurned ? "\(deck.sides(of: card).asked). Answer: \(deck.sides(of: card).answer)" : deck.sides(of: card).asked)
                if isTurned {
                    HStack(spacing: AppTheme.Spacing.md) {
                        reply("Didn't Know", .again, card, key: "1")
                        reply("Knew It", .good, card, key: "2")
                        reply("Easy", .easy, card, key: "3")
                    }
                } else if deck.isTyped == true {
                    HStack(spacing: AppTheme.Spacing.md) {
                        TextField("Your answer", text: $typed)
                            .textFieldStyle(.roundedBorder)
                            .focused($isTyping)
                            .onSubmit(turn)
                            .frame(maxWidth: 360)
                        Button("Show Answer", action: turn)
                    }
                    .controlSize(.large)
                    .frame(height: 44)
                    // Each card has a box of its own, with the keyboard in it.
                    .id(id)
                    .task(id: id) {
                        // Asked for at once, the second card's box didn't get it.
                        try? await Task.sleep(for: .milliseconds(150))
                        isTyping = true
                    }
                } else {
                    Button("Show Answer", action: turn)
                        .keyboardShortcut(.space, modifiers: [])
                        .controlSize(.large)
                        .frame(height: 44)
                }
            }
            .padding(AppTheme.Spacing.xl)
        } else if total > 0 {
            ContentUnavailableView {
                Label("All done", systemImage: "checkmark.circle")
            } description: {
                Text(nextDue)
            } actions: {
                Button("Back to the Deck", action: finish).keyboardShortcut(.defaultAction)
                Button("Take Back the Last Answer", action: takeBack).buttonStyle(.link)
            }
        } else {
            Color.clear.onAppear {
                let due = deck.due()
                queue = (due.isEmpty ? deck.cards.shuffled() : due).filter { !$0.isBlank }.map(\.id)
                total = queue.count
                if queue.isEmpty { finish() }
            }
        }
    }

    private func turn() {
        isTyping = false
        withAnimation(.spring(duration: 0.35)) { isTurned = true }
    }

    private var nextDue: String {
        guard let next = deck.nextDue else { return "" }
        return "The next card is due \(max(next, Date().addingTimeInterval(60)).formatted(.relative(presentation: .named)))."
    }

    private func face(of card: StudyCard) -> some View {
        let sides = deck.sides(of: card)
        return VStack(spacing: AppTheme.Spacing.lg) {
            Text(sides.asked)
                .font(.system(size: isTurned ? 17 : 24, weight: .semibold))
                .foregroundStyle(isTurned ? AppTheme.Colors.textSecondary : AppTheme.Colors.textPrimary)
            if isTurned {
                Divider().frame(width: 80)
                Text(sides.answer)
                    .font(.system(size: 21))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .transition(.opacity)
                if deck.isTyped == true, !typed.allSatisfy(\.isWhitespace) {
                    let isRight = StudyDeck.isRight(typed, for: sides.answer)
                    Label(isRight ? "Just what you wrote" : "You wrote: \(typed)", systemImage: isRight ? "checkmark.circle.fill" : "pencil")
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(isRight ? AppTheme.Colors.accentGreen : AppTheme.Colors.textSecondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.5)
        .padding(AppTheme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(AppTheme.Colors.backgroundSecondary)
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(isTurned ? AppTheme.Colors.accentPrimary.opacity(0.6) : AppTheme.Colors.border, lineWidth: 1.5)
                }
        }
        .contentShape(Rectangle())
    }

    private func takeBack() {
        guard let last, var changed = dataStore.studyDecks.first(where: { $0.id == deck.id }),
              let index = changed.cards.firstIndex(where: { $0.id == last.card.id }) else { return }
        self.last = nil
        changed.cards[index] = last.card
        dataStore.saveDeck(changed)
        queue = last.queue
        typed = ""
        isTurned = true
    }

    private func reply(_ title: String, _ reply: StudyCard.Reply, _ card: StudyCard, key: KeyEquivalent) -> some View {
        Button {
            guard var changed = dataStore.studyDecks.first(where: { $0.id == deck.id }),
                  let index = changed.cards.firstIndex(where: { $0.id == card.id }) else { return }
            last = (changed.cards[index], queue)
            changed.cards[index].answer(reply)
            dataStore.saveDeck(changed)
            isTurned = false
            typed = ""
            queue.removeFirst()
            if reply == .again { queue.append(card.id) }
        } label: {
            VStack(spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(card.wait(after: reply)).font(AppTheme.Typography.captionSecondary).foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .frame(width: 120, height: 34)
        }
        .keyboardShortcut(key, modifiers: [])
        .help("Press \(String(key.character))")
        .accessibilityLabel(title)
    }
}

/// The cards as questions with answers to choose from.
private struct QuizSession: View {
    let deck: StudyDeck
    let dataStore: DataStore
    let finish: () -> Void

    @State private var questions: [QuizQuestion] = []
    @State private var place = 0
    @State private var chosen: String?
    @State private var right = 0
    @State private var missed: [StudyCard] = []

    var body: some View {
        if questions.indices.contains(place) {
            let question = questions[place]
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                HStack {
                    Text("Question \(place + 1) of \(questions.count)")
                    Spacer()
                    Text("\(right) right")
                }
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .monospacedDigit()
                Text(question.card.front)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(spacing: AppTheme.Spacing.sm) {
                        ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                            self.choice(choice, number: index + 1, in: question)
                        }
                    }
                    .padding(1)
                }
                HStack {
                    Spacer()
                    Button(place + 1 == questions.count ? "See Result" : "Next") {
                        chosen = nil
                        place += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil)
                }
            }
            .padding(AppTheme.Spacing.xl)
        } else if questions.isEmpty {
            Color.clear.onAppear {
                var generator = SystemRandomNumberGenerator()
                questions = QuizQuestion.quiz(of: deck.cards.filter { !$0.isBlank }, using: &generator)
                if questions.isEmpty { finish() }
            }
        } else {
            VStack(spacing: 0) {
                result
                if !missed.isEmpty { answers }
            }
        }
    }

    private var result: some View {
        ContentUnavailableView {
            Label("\(right) of \(questions.count) right", systemImage: right == questions.count ? "star.fill" : "checkmark.circle")
        } description: {
            Text(right == questions.count ? "You know all of it." : "The ones you missed are due again when you study the cards.")
        } actions: {
            if !missed.isEmpty { Button("Try the Missed Ones Again", action: again) }
            Button("Back to the Deck", action: finish).keyboardShortcut(.defaultAction)
        }
    }

    /// What was missed, to read over.
    private var answers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(missed) { card in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.front).foregroundStyle(AppTheme.Colors.textSecondary)
                        Text(card.back).fontWeight(.medium).foregroundStyle(AppTheme.Colors.textPrimary)
                    }
                    .font(AppTheme.Typography.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(AppTheme.Spacing.lg)
        }
        .frame(maxHeight: 200)
        .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
    }

    /// Asks the missed ones once more, among the other answers of the deck.
    private func again() {
        var generator = SystemRandomNumberGenerator()
        let ids = Set(missed.map(\.id))
        questions = QuizQuestion.quiz(of: deck.cards.filter { !$0.isBlank }, only: ids, using: &generator)
        missed = []
        right = 0
        place = 0
        chosen = nil
        if questions.isEmpty { finish() }
    }

    private func choice(_ choice: String, number: Int, in question: QuizQuestion) -> some View {
        let isRight = choice == question.card.back
        let mark: Color? = chosen == nil ? nil : isRight ? AppTheme.Colors.accentGreen : choice == chosen ? AppTheme.Colors.accentRed : nil
        return Button {
            guard chosen == nil else { return }
            chosen = choice
            if isRight { right += 1 } else { miss(question.card) }
        } label: {
            HStack(spacing: AppTheme.Spacing.md) {
                Text("\(number)").foregroundStyle(AppTheme.Colors.textTertiary).monospacedDigit()
                Text(choice)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let mark { Image(systemName: isRight ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(mark) }
            }
            .padding(AppTheme.Spacing.md)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                    .fill((mark ?? AppTheme.Colors.textPrimary).opacity(mark == nil ? 0.04 : 0.12))
                    .overlay {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius).stroke(mark ?? AppTheme.Colors.border, lineWidth: 1)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [])
        .accessibilityLabel(choice)
        .accessibilityValue(chosen == nil ? "" : isRight ? "Right answer" : choice == chosen ? "Wrong" : "")
    }

    /// Asked again soon. One answered right was picked from four, which isn't
    /// knowing it by heart, so it keeps its place.
    private func miss(_ card: StudyCard) {
        missed.append(card)
        guard var changed = dataStore.studyDecks.first(where: { $0.id == deck.id }),
              let index = changed.cards.firstIndex(where: { $0.id == card.id }) else { return }
        changed.cards[index].answer(.again)
        dataStore.saveDeck(changed)
    }
}
