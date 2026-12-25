import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    /// File → Slides…; the note's object is a `Presentation.ID` to open, if any.
    static let showSlides = Notification.Name("LocalMind.showSlides")
}

extension EnvironmentValues {
    /// Makes a presentation of a text and shows it.
    @Entry var makeSlides: ((_ title: String, _ text: String) -> Void)?
}

/// Has the model write a presentation, and goes on with the sheet closed.
@Observable
final class SlideMaker {
    static let shared = SlideMaker()

    private(set) var making: String?
    private(set) var madeCount = 0
    var failure: String?
    /// Asks for the same once more.
    private(set) var again: (() -> Void)?
    private var task: Task<Void, Never>?

    func make(_ title: String, from text: String?, count: Int = 8, dataStore: DataStore, aiManager: AIServiceManager) {
        guard making == nil else { return }
        again = { [weak self] in self?.make(title, from: text, count: count, dataStore: dataStore, aiManager: aiManager) }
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
            let limit = max(3_000, min(aiManager.contextWindow * 3 / 2, 40_000))
            var reply = ""
            /// Enough of it to go on from isn't thrown away.
            func keepWhatsWritten() -> Int {
                let written = SlideWriting.whole(in: reply)
                guard written.slides.count > 2, profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return 0 }
                keep(written)
                return written.slides.count
            }
            func keep(_ written: (title: String?, slides: [Slide])) {
                var deck = Presentation(title: written.title ?? title, slides: written.slides)
                // The look last chosen is likely wanted again.
                deck.look = dataStore.presentationsForActiveProfile.first?.look ?? .paper
                dataStore.savePresentation(deck)
                NotificationCenter.default.post(name: .showSlides, object: deck.id)
            }
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: SlideWriting.prompt(
                        topic: title, text: text.map { StudyCards.sample(of: $0, limit: limit) }, count: count,
                        language: WritingLanguage.name(of: text ?? title)
                    ))],
                    systemPrompt: SlideWriting.instructions,
                    modelOverride: nil,
                    parameters: aiManager.writingParameters(temperature: 0.5),
                    tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: {
                        reply += $0
                        if $0.contains("\n") { madeCount = SlideWriting.read(reply).slides.count }
                    }
                )
                try Task.checkCancellation()
                guard profile == UserDefaults.standard.string(forKey: "activeProfileID") else { return }
                let written = SlideWriting.read(await aiManager.withoutStrayWords(reply, source: text ?? title))
                guard written.slides.count > 1 else {
                    failure = "The model didn't write any slides. Try again, or choose a larger model."
                    return
                }
                keep(written)
            } catch {
                let count = keepWhatsWritten()
                if !Task.isCancelled {
                    failure = (count > 0 ? "Only the first \(count) slides were written. " : "") + error.localizedDescription
                }
            }
        }
    }

    func stop() { task?.cancel() }

    // MARK: One slide

    /// The slide being changed.
    private(set) var changing: UUID?
    private(set) var changeAsked: SlideWriting.Change?
    var changeFailure: String?
    private var changeTask: Task<Void, Never>?

    func change(_ slide: Slide, _ change: SlideWriting.Change, in deck: Presentation, aiManager: AIServiceManager, then: @escaping (Slide) -> Void) {
        guard changing == nil else { return }
        changeFailure = nil
        guard let service = aiManager.currentService else {
            changeFailure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        changing = slide.id
        changeAsked = change
        changeTask = Task {
            defer { changing = nil }
            do {
                let reply = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: [ChatMessage(role: .user, content: SlideWriting.prompt(
                        change, slide: slide, in: deck,
                        language: WritingLanguage.name(of: ([deck.title] + deck.slides.flatMap { [$0.title] + $0.points }).joined(separator: "\n"))
                    ))],
                    systemPrompt: SlideWriting.instructions,
                    modelOverride: nil,
                    parameters: aiManager.writingParameters(temperature: 0.5),
                    tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: { _ in }
                ).text
                let whole = await aiManager.withoutStrayWords(reply, source: ([slide.title] + slide.points).joined(separator: "\n"))
                try Task.checkCancellation()
                guard let new = SlideWriting.changed(slide, change, by: whole) else {
                    changeFailure = "The model didn't write the slide. Try again, or choose a larger model."
                    return
                }
                then(new)
            } catch {
                if !Task.isCancelled { changeFailure = error.localizedDescription }
            }
        }
    }

    func stopChange() { changeTask?.cancel() }
}

struct SlidesCommandReceiver: ViewModifier {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    @State private var isShown = false
    @State private var deckID: UUID?
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .environment(\.makeSlides) { title, text in
                SlideMaker.shared.make(title, from: text, dataStore: dataStore, aiManager: aiManager)
                deckID = nil
                isShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showSlides)) { note in
                let wanted = note.object as? UUID
                guard wanted == nil || note.userInfo != nil ? controlActiveState == .key : isShown else { return }
                deckID = wanted
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                SlidesView(dataStore: dataStore, aiManager: aiManager, deckID: $deckID) { isShown = false }
            }
    }
}

/// Presentations: made, changed on the slide itself, shown and saved.
struct SlidesView: View {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    @Binding var deckID: UUID?
    let close: () -> Void

    @State private var topic = ""
    @State private var count = 8
    @State private var pendingDeletion: Presentation?

    private var maker: SlideMaker { .shared }
    private var deck: Presentation? { dataStore.presentationsForActiveProfile.first { $0.id == deckID } }

    var body: some View {
        VStack(spacing: 0) {
            if let deck {
                SlideEditor(deck: deck, dataStore: dataStore, aiManager: aiManager, back: { deckID = nil }, close: close)
                    .id(deck.id)
            } else {
                HStack {
                    Text("Slides").font(AppTheme.Typography.title)
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.cancelAction)
                }
                .padding(AppTheme.Spacing.lg)
                Divider().overlay(AppTheme.Colors.divider)
                all
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .frame(width: 880, height: 600)
        .background(AppTheme.Colors.backgroundPrimary)
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { deck in
            Button("Delete", role: .destructive) { dataStore.deletePresentation(deck) }
        } message: { deck in
            Text("Its \(deck.slides.count) slides are gone for good.")
        }
    }

    private var all: some View {
        let decks = dataStore.presentationsForActiveProfile
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Slides about…", text: $topic, prompt: Text("Slides about… (why bees matter, our plan for spring)"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(make)
                Picker("Slides", selection: $count) {
                    ForEach([5, 8, 12, 16], id: \.self) { Text("\($0) slides").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button("Make Slides", action: make)
                    .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || maker.making != nil)
            }
            if let making = maker.making {
                MakingRow(text: maker.madeCount == 0 ? "Writing slides about \u{201C}\(making)\u{201D}…" : "\(maker.madeCount) slide\(maker.madeCount == 1 ? "" : "s") so far…") { maker.stop() }
            }
            if let failure = maker.failure { NotMadeRow(failure: failure, tryAgain: maker.again) }
            if decks.isEmpty {
                ContentUnavailableView(
                    "A talk, ready to give", systemImage: "rectangle.on.rectangle",
                    description: Text("Name a topic above, or choose Make Slides in an answer's More menu or a document's. Show them from here, or go on in PowerPoint or Keynote.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.lg), count: 3), spacing: AppTheme.Spacing.lg) {
                        ForEach(decks) { deck in
                            Button { deckID = deck.id } label: { tile(deck) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(deck.title), \(deck.slides.count) slides")
                                .contextMenu { Button("Delete…", role: .destructive) { pendingDeletion = deck } }
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func tile(_ deck: Presentation) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let first = deck.slides.first {
                SlideThumbnail(slide: first, layout: deck.layout(at: 0), look: deck.look)
            }
            Text(deck.title).font(AppTheme.Typography.callout.weight(.medium)).lineLimit(1)
            Text("\(deck.slides.count) slides")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
        }
        .contentShape(Rectangle())
    }

    private func make() {
        let asked = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, maker.making == nil else { return }
        topic = ""
        maker.make(asked, from: nil, count: count, dataStore: dataStore, aiManager: aiManager)
    }
}

private struct SlideThumbnail: View {
    let slide: Slide
    let layout: Presentation.Layout
    let look: Presentation.Look

    var body: some View {
        FittedSlide(slide: slide, layout: layout, look: look)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.Colors.border, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct SlideEditor: View {
    let deck: Presentation
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let back: () -> Void
    let close: () -> Void

    @State private var selected: UUID?
    @State private var failure: String?
    @Environment(\.undoManager) private var undoManager
    private var maker: SlideMaker { .shared }

    private var place: Int { deck.slides.firstIndex { $0.id == selected } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: 0) {
                list.frame(width: 190)
                Divider().overlay(AppTheme.Colors.divider)
                page
            }
        }
        .onAppear {
            if selected == nil { selected = deck.slides.first?.id }
            maker.changeFailure = nil
        }
        .alert("Couldn’t Save It", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HoverIconButton(systemName: "chevron.left", size: 14, helpText: "All presentations", action: back)
            TextField("Title", text: Binding { deck.title } set: { new in change { $0.title = new } })
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.title)
            Menu {
                ForEach(Presentation.Look.allCases, id: \.self) { look in
                    Button { change { $0.look = look } } label: {
                        if deck.look == look { Label(look.name, systemImage: "checkmark") } else { Text(look.name) }
                    }
                }
            } label: {
                Label("Look", systemImage: "paintpalette")
            }
            .fixedSize()
            Menu {
                Button("PowerPoint…") { save(as: "pptx") }
                Button("PDF…") { save(as: "pdf") }
            } label: {
                Label("Save As", systemImage: "square.and.arrow.down")
            }
            .fixedSize()
            Button { SlideShow.shared.start(deck, at: place) } label: { Label("Show", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Show the slides on the whole screen, from this one (⌘↩). N shows the notes, Esc ends it.")
                .disabled(deck.slides.isEmpty)
            Button("Done", action: close).keyboardShortcut(.cancelAction)
        }
        .padding(AppTheme.Spacing.lg)
    }

    private var list: some View {
        List(selection: $selected) {
            ForEach(Array(deck.slides.enumerated()), id: \.element.id) { index, slide in
                SlideThumbnail(slide: slide, layout: deck.layout(at: index), look: deck.look)
                    .padding(.vertical, 2)
                    .tag(slide.id)
                    .accessibilityElement()
                    .accessibilityHidden(false)
                    .accessibilityLabel("Slide \(index + 1): \(slide.title)")
                    .contextMenu {
                        Button("Duplicate") { insert(Slide(title: slide.title, points: slide.points, notes: slide.notes), after: index) }
                        Button("Delete", role: .destructive) { remove(slide) }.disabled(deck.slides.count < 2)
                    }
            }
            .onMove { from, to in change { $0.slides.move(fromOffsets: from, toOffset: to) } }
        }
        .scrollContentBackground(.hidden)
        .onDeleteCommand { if deck.slides.count > 1, deck.slides.indices.contains(place) { remove(deck.slides[place]) } }
        .safeAreaInset(edge: .bottom) {
            Button("Add a Slide", systemImage: "plus") { insert(Slide(title: "", points: [""]), after: place) }
                .buttonStyle(.roomy)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .padding(AppTheme.Spacing.sm)
        }
    }

    @ViewBuilder
    private var page: some View {
        if deck.slides.indices.contains(place) {
            let slide = deck.slides[place]
            let edited = Binding { deck.slides.first { $0.id == slide.id } ?? slide } set: { new in
                change { deck in
                    if let index = deck.slides.firstIndex(where: { $0.id == slide.id }) { deck.slides[index] = new }
                }
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                FittedSlide(slide: slide, layout: deck.layout(at: place), look: deck.look, edited: edited)
                    .id(slide.id)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                HStack(spacing: AppTheme.Spacing.md) {
                    Button("Add a Point", systemImage: "plus") { edited.wrappedValue.points.append("") }
                    if slide.points.count > 0 {
                        Button("Remove the Last Point", systemImage: "minus") {
                            var new = edited.wrappedValue
                            guard !new.points.isEmpty else { return }
                            new.points.removeLast()
                            replace(with: new, "Remove Point")
                        }
                    }
                    Spacer()
                    // The opening one has but a title often enough.
                    if maker.changing == nil, place > 0 || slide.title.isEmpty, slide.points.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        Button("Write This Slide", systemImage: "wand.and.stars") { have(.write, edited.wrappedValue) }
                            .help("Have the model write it, from its title and the slides around it. ⌘Z takes it back")
                    }
                    if maker.changing != nil {
                        ProgressView().controlSize(.small)
                        Text(maker.changeAsked == .write ? "Writing the slide…" : "Changing the slide…").foregroundStyle(AppTheme.Colors.textSecondary)
                        Button("Stop") { maker.stopChange() }
                    } else {
                        Menu {
                            ForEach(SlideWriting.Change.ofWritten, id: \.self) { change in
                                Button(change.name) { have(change, edited.wrappedValue) }
                            }
                        } label: {
                            Label("Change This Slide", systemImage: "wand.and.stars")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Have the model change this slide. ⌘Z takes it back")
                    }
                }
                .buttonStyle(.roomy)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                if let failure = maker.changeFailure { NotMadeRow(failure: failure) }
                TextField("Notes", text: edited.notes, prompt: Text("Notes: what to say while this slide is up"), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(AppTheme.Typography.callout)
                    .lineLimit(2...5)
                    .padding(AppTheme.Spacing.sm)
                    .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.Colors.backgroundSecondary))
                Spacer(minLength: 0)
            }
            .padding(AppTheme.Spacing.lg)
        }
    }

    /// Changes the deck as it is now, not as it was when this was drawn.
    private func change(_ edit: (inout Presentation) -> Void) {
        guard let current = dataStore.presentationsForActiveProfile.first(where: { $0.id == deck.id }) else { return }
        var changed = current
        edit(&changed)
        if changed != current { dataStore.savePresentation(changed) }
    }

    private func have(_ change: SlideWriting.Change, _ slide: Slide) {
        maker.change(slide, change, in: deck, aiManager: aiManager) { replace(with: $0, change.name) }
    }

    /// Puts `new` in place of the slide it was made of, and can take it back.
    private func replace(with new: Slide, _ name: String) {
        Self.replace(with: new, in: deck.id, of: dataStore, undo: undoManager)
        undoManager?.setActionName(name)
    }

    private static func replace(with new: Slide, in deck: UUID, of store: DataStore, undo: UndoManager?) {
        guard var changed = store.presentations.first(where: { $0.id == deck }),
              let index = changed.slides.firstIndex(where: { $0.id == new.id }) else { return }
        let old = changed.slides[index]
        changed.slides[index] = new
        store.savePresentation(changed)
        undo?.registerUndo(withTarget: store) { store in
            MainActor.assumeIsolated { replace(with: old, in: deck, of: store, undo: undo) }
        }
    }

    /// Takes the slide out, and undone puts it back where it was.
    private static func setSlide(_ slide: Slide, at place: Int?, in deck: UUID, of store: DataStore, undo: UndoManager?) {
        guard var changed = store.presentations.first(where: { $0.id == deck }) else { return }
        let was = changed.slides.firstIndex { $0.id == slide.id }
        // As it is now, with what was changed on it since.
        let slide = was.map { changed.slides[$0] } ?? slide
        changed.slides.removeAll { $0.id == slide.id }
        if let place { changed.slides.insert(slide, at: min(place, changed.slides.count)) }
        store.savePresentation(changed)
        undo?.registerUndo(withTarget: store) { store in
            MainActor.assumeIsolated { setSlide(slide, at: was, in: deck, of: store, undo: undo) }
        }
    }

    private func insert(_ slide: Slide, after index: Int) {
        change { $0.slides.insert(slide, at: min(index + 1, $0.slides.count)) }
        selected = slide.id
    }

    private func remove(_ slide: Slide) {
        let next = deck.slides.indices.contains(place + 1) ? deck.slides[place + 1].id : deck.slides.dropLast().last?.id
        if slide.id == selected { selected = next }
        Self.setSlide(slide, at: nil, in: deck.id, of: dataStore, undo: undoManager)
        undoManager?.setActionName("Delete Slide")
    }

    private func save(as ext: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: deck.title)).\(ext)"
        let deck = deck
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                guard let data = ext == "pdf" ? deck.pdf() : PowerPointDocument.data(for: deck) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
