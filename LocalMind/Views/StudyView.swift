import SwiftUI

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
    private var task: Task<Void, Never>?

    /// Cards about `title`, from `text` where there is one.
    func make(_ title: String, from text: String?, count: Int = 12, dataStore: DataStore, aiManager: AIServiceManager) {
        guard making == nil else { return }
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        making = title
        madeCount = 0
        failure = nil
        task = Task {
            defer { making = nil }
            // About half the window for the text, at some three characters a
            // token, so there's room for the cards.
            let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 40_000))
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: StudyCards.prompt(
                        topic: title, text: text.map { StudyCards.sample(of: $0, limit: limit) }, count: count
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
                guard !cards.isEmpty else {
                    failure = "The model didn't make any cards. Try again, or choose a larger model."
                    return
                }
                let deck = StudyDeck(title: title, cards: cards)
                dataStore.saveDeck(deck)
                NotificationCenter.default.post(name: .showStudy, object: deck.id)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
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
                    DeckPage(deck: deck, dataStore: dataStore, study: { mode = .cards }, quiz: { mode = .quiz })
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
            Text(deck?.title ?? "Study")
                .font(AppTheme.Typography.title)
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .lineLimit(1)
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
                Button("Make Cards", action: make)
                    .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || maker.making != nil)
            }
            if let making = maker.making {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(maker.madeCount == 0 ? "Making cards about \u{201C}\(making)\u{201D}…" : "\(maker.madeCount) card\(maker.madeCount == 1 ? "" : "s") so far…")
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Stop") { maker.stop() }.controlSize(.small)
                }
                .font(AppTheme.Typography.callout)
            }
            if let failure = maker.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
            }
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

    private func make() {
        let asked = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, maker.making == nil else { return }
        topic = ""
        maker.make(asked, from: nil, dataStore: dataStore, aiManager: aiManager)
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
    let study: () -> Void
    let quiz: () -> Void

    var body: some View {
        let due = deck.due().count
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.md) {
                Button(due == 0 ? "Go Through All" : "Study \(due) Card\(due == 1 ? "" : "s")", action: study)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(deck.cards.isEmpty)
                Button("Take a Quiz", action: quiz)
                    .disabled(Set(deck.cards.map(\.back)).count < 2)
                Spacer()
                KnownBar(deck: deck).frame(width: 140)
            }
            .controlSize(.large)
            .padding(AppTheme.Spacing.lg)
            List {
                ForEach(deck.cards) { card in
                    HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                        field("Question", text: binding(card, \.front)).fontWeight(.medium)
                        field("Answer", text: binding(card, \.back))
                        HoverIconButton(systemName: "minus.circle", size: 12, helpText: "Remove this card") {
                            var changed = deck
                            changed.cards.removeAll { $0.id == card.id }
                            dataStore.saveDeck(changed)
                        }
                    }
                }
                Button("Add a Card", systemImage: "plus") {
                    var changed = deck
                    changed.cards.append(StudyCard(front: "", back: ""))
                    dataStore.saveDeck(changed)
                }
                .buttonStyle(.roomy)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
            }
            .scrollContentBackground(.hidden)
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
            var changed = deck
            guard let index = changed.cards.firstIndex(where: { $0.id == card.id }), changed.cards[index][keyPath: part] != new else { return }
            changed.cards[index][keyPath: part] = new
            dataStore.saveDeck(changed)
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

    var body: some View {
        if let id = queue.first, let card = deck.cards.first(where: { $0.id == id }) {
            VStack(spacing: AppTheme.Spacing.xl) {
                ProgressView(value: Double(max(total - queue.count, 0)), total: Double(max(total, 1)))
                    .accessibilityLabel("\(queue.count) left")
                Button { withAnimation(.spring(duration: 0.35)) { isTurned = true } } label: { face(of: card) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isTurned ? "\(card.front). Answer: \(card.back)" : card.front)
                if isTurned {
                    HStack(spacing: AppTheme.Spacing.md) {
                        reply("Didn't Know", .again, card, key: "1")
                        reply("Knew It", .good, card, key: "2")
                        reply("Easy", .easy, card, key: "3")
                    }
                } else {
                    Button("Show Answer") { withAnimation(.spring(duration: 0.35)) { isTurned = true } }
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
            }
        } else {
            Color.clear.onAppear {
                let due = deck.due()
                queue = (due.isEmpty ? deck.cards.shuffled() : due).filter { !$0.front.isEmpty }.map(\.id)
                total = queue.count
                if queue.isEmpty { finish() }
            }
        }
    }

    private var nextDue: String {
        guard let next = deck.cards.map(\.due).min() else { return "" }
        return "The next card is due \(max(next, Date().addingTimeInterval(60)).formatted(.relative(presentation: .named)))."
    }

    private func face(of card: StudyCard) -> some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Text(card.front)
                .font(.system(size: isTurned ? 17 : 24, weight: .semibold))
                .foregroundStyle(isTurned ? AppTheme.Colors.textSecondary : AppTheme.Colors.textPrimary)
            if isTurned {
                Divider().frame(width: 80)
                Text(card.back)
                    .font(.system(size: 21))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .transition(.opacity)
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

    private func reply(_ title: String, _ reply: StudyCard.Reply, _ card: StudyCard, key: KeyEquivalent) -> some View {
        Button {
            var changed = deck
            guard let index = changed.cards.firstIndex(where: { $0.id == card.id }) else { return }
            changed.cards[index].answer(reply)
            dataStore.saveDeck(changed)
            isTurned = false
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
                questions = QuizQuestion.quiz(of: deck.cards.filter { !$0.front.isEmpty && !$0.back.isEmpty }, using: &generator)
                if questions.isEmpty { finish() }
            }
        } else {
            ContentUnavailableView {
                Label("\(right) of \(questions.count) right", systemImage: right == questions.count ? "star.fill" : "checkmark.circle")
            } description: {
                Text(right == questions.count ? "You know all of it." : "The ones you missed are due again when you study the cards.")
            } actions: {
                Button("Back to the Deck", action: finish).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func choice(_ choice: String, number: Int, in question: QuizQuestion) -> some View {
        let isRight = choice == question.card.back
        let mark: Color? = chosen == nil ? nil : isRight ? AppTheme.Colors.accentGreen : choice == chosen ? AppTheme.Colors.accentRed : nil
        return Button {
            guard chosen == nil else { return }
            chosen = choice
            if isRight { right += 1 } else { missed(question.card) }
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
    private func missed(_ card: StudyCard) {
        var changed = deck
        guard let index = changed.cards.firstIndex(where: { $0.id == card.id }) else { return }
        changed.cards[index].answer(.again)
        dataStore.saveDeck(changed)
    }
}
