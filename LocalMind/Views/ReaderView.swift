import SwiftUI
import UniformTypeIdentifiers

/// The Reader window: a shelf of books and articles, and the one being read
/// with the model at hand.
struct ReaderView: View {
    static let windowID = "reader"

    let dataStore: DataStore
    let aiManager: AIServiceManager

    @AppStorage("activeProfileID") private var profileID = ""
    @State private var desk = ReadingDesk.shared
    @State private var isTargeted = false

    var body: some View {
        Group {
            if let book = desk.book, dataStore.readingBooksForActiveProfile.contains(where: { $0.id == book.id }) {
                BookPage(book: book, desk: desk, dataStore: dataStore, aiManager: aiManager).id(book.id)
            } else {
                Shelf(books: dataStore.readingBooksForActiveProfile, desk: desk, dataStore: dataStore)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppTheme.Colors.accentPrimary, lineWidth: isTargeted ? 3 : 0)
                .padding(4)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            desk.wanted += urls.map { $0.isFileURL ? .file($0) : .page($0) }
            desk.addWanted(to: dataStore)
            return !urls.isEmpty
        } isTargeted: { isTargeted = $0 }
        .onAppear { desk.addWanted(to: dataStore) }
        .onChange(of: desk.wanted.count) { desk.addWanted(to: dataStore) }
        // What was scrolled to in the last second isn't saved yet.
        .onDisappear { desk.close(in: dataStore) }
        // Someone else's book stayed on the screen, and went on being read
        // aloud.
        .onChange(of: profileID) { desk.close(in: dataStore) }
        // Quitting doesn't close the window first.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in desk.save(in: dataStore) }
    }
}

// MARK: - The shelf

private struct Shelf: View {
    let books: [ReadingBook]
    let desk: ReadingDesk
    let dataStore: DataStore

    @State private var address = ""
    @State private var pendingDeletion: ReadingBook?
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Web page to read", text: $address, prompt: Text("Paste a web address to read"))
                    .textFieldStyle(.roundedBorder)
                    .focused($isAddressFocused)
                    .onSubmit(addPage)
                if desk.isAdding { ProgressView().controlSize(.small) }
                addMenu
            }
            if let failure = desk.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
            }
            if books.isEmpty {
                ContentUnavailableView {
                    Label("Something good to read", systemImage: "book")
                } description: {
                    Text("Add a book, a paper or an article. Select any passage to have it explained or translated, and pick up where you left off with a short reminder of what happened.")
                } actions: {
                    Button("Open a File…", action: choose)
                    Button("Try a Short Story") {
                        desk.wanted.append(.text(title: "The Lamplighter\u{2019}s Map", text: BookText.story, source: "localmind-story"))
                    }
                    .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: AppTheme.Spacing.xl, alignment: .top)], alignment: .leading, spacing: AppTheme.Spacing.xl) {
                        ForEach(books) { book in
                            BookCover(book: book) { desk.open(book, in: dataStore) }
                                .contextMenu { Button("Take Off the Shelf…", role: .destructive) { pendingDeletion = book } }
                        }
                    }
                    .padding(.vertical, AppTheme.Spacing.sm)
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
        .confirmationDialog(
            "Take \u{201C}\(pendingDeletion?.title ?? "")\u{201D} off the shelf?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { book in
            Button("Take Off", role: .destructive) { dataStore.deleteReadingBook(book) }
        } message: { book in
            Text(book.marks.isEmpty ? "The file or page it’s from isn’t touched." : "Its highlights and answers go with it. The file or page it’s from isn’t touched.")
        }
    }

    private var addMenu: some View {
        let documents = KnowledgeBaseStore.shared.documents.filter { $0.noteID == nil && !TableDesk.isTable($0.file) }
        return Group {
            if documents.isEmpty {
                Button("Open a File…", action: choose)
            } else {
                Menu("Add") {
                    Button("File…", action: choose)
                    Section("Your Documents") {
                        ForEach(documents.prefix(40)) { document in
                            Button(document.name) { desk.wanted.append(.init(document)) }
                        }
                    }
                }
                .fixedSize()
            }
        }
        .disabled(desk.isAdding)
    }

    private func addPage() {
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let url = WebPageImporter.webAddress(from: address) else {
            desk.failure = "\u{201C}\(address)\u{201D} isn’t a web address."
            return
        }
        address = ""
        desk.wanted.append(.page(url))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose books, papers or other texts to read."
        guard panel.runModal() == .OK else { return }
        desk.wanted += panel.urls.map { .file($0) }
    }
}

extension ReadingDesk.Wanted {
    /// Its file, which knows its chapters; what was read of it when that's
    /// gone.
    init(_ document: KnowledgeDocument) {
        if let file = document.file {
            self = .file(file)
        } else {
            self = .text(title: document.name, text: KnowledgeBaseStore.shared.text(of: document), source: document.webAddress)
        }
    }
}

private struct BookCover: View {
    let book: ReadingBook
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    /// The same each time.
    private var color: Color { SeriesColor.at(book.title.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 600 }, .dark) }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(LinearGradient(colors: [color, color.mix(with: .black, by: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Rectangle().fill(.black.opacity(0.18)).frame(width: 5)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title)
                            .font(.system(size: 16, weight: .semibold, design: .serif))
                            .lineLimit(6)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if let author = book.author {
                            Text(author).font(.system(size: 11, design: .serif)).lineLimit(2).opacity(0.85)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
                    .padding(.leading, 16)
                    .padding([.vertical, .trailing], 12)
                }
                .aspectRatio(0.7, contentMode: .fit)
                .shadow(color: .black.opacity(isHovering ? 0.35 : 0.2), radius: isHovering ? 8 : 4, y: 3)
                ProgressView(value: book.progress).controlSize(.mini)
                Text(status)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(book.title)
        // The progress bar in it made it a group nobody could press.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(book.title), \(status)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    private var status: String {
        if book.progress >= 0.995 { return "Finished" }
        return book.reached == 0 ? ReadingBook.duration(book.minutesLeft) : "\(Int(book.progress * 100))%, \(ReadingBook.duration(book.minutesLeft)) left"
    }
}

// MARK: - Reading

private struct BookPage: View {
    let book: ReadingBook
    let desk: ReadingDesk
    let dataStore: DataStore
    let aiManager: AIServiceManager

    @AppStorage("readerTextSize") private var textSize = 18.0
    @AppStorage("readerShowsNotes") private var showsNotes = true
    @AppStorage("readerAvoidsSpoilers") private var isSoFar = true
    @State private var selection: NSRange?
    @State private var question = ""
    @FocusState private var isAsking: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
                .onChange(of: desk.speaker.word) { desk.follow($1, after: $0) }
                // What went wrong is said there.
                .onChange(of: desk.failure) { if desk.failure != nil { showsNotes = true } }
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let chapter = desk.chapter {
                        ReadingPane(
                            chapter: chapter, text: desk.text, headings: book.headings, marks: book.marks, jump: desk.jump, size: textSize,
                            spoken: desk.speaker.word,
                            moved: { desk.moved(first: $0, last: $1, in: dataStore) }, selected: { selection = $0 }, turn: { desk.turn($0) }
                        )
                        .overlay(alignment: .bottom) { if selection != nil { selectionBar.padding(.bottom, AppTheme.Spacing.md) } }
                    }
                    footer
                }
                if showsNotes {
                    Divider().overlay(AppTheme.Colors.divider)
                    side.frame(width: 300)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HoverIconButton(systemName: "chevron.left", size: 14, helpText: "All books") { desk.close(in: dataStore) }
            VStack(alignment: .leading, spacing: 1) {
                Text(book.title).font(AppTheme.Typography.headline).lineLimit(1)
                if let author = book.author {
                    Text(author).font(AppTheme.Typography.captionSecondary).foregroundStyle(AppTheme.Colors.textTertiary).lineLimit(1)
                }
            }
            Spacer(minLength: AppTheme.Spacing.md)
            if desk.chapters.count > 1 {
                Menu {
                    ForEach(Array(desk.chapters.enumerated()), id: \.offset) { index, chapter in
                        Button { desk.begin(chapter) } label: {
                            if index == desk.chapterIndex { Label(chapter.title, systemImage: "checkmark") } else { Text(chapter.title) }
                        }
                    }
                } label: {
                    Text(desk.chapter?.title ?? "Contents").lineLimit(1)
                }
                .frame(maxWidth: 220)
                .fixedSize(horizontal: true, vertical: false)
                .help("Contents")
                .accessibilityLabel("Contents")
            }
            HoverIconButton(
                systemName: desk.speaker.isSpeaking && !desk.speaker.isPaused ? "pause.fill" : "speaker.wave.2", size: 14,
                helpText: !desk.speaker.isSpeaking ? "Read aloud" : desk.speaker.isPaused ? "Go on reading aloud" : "Pause"
            ) { desk.readAloud(from: selection?.location) }
            if desk.speaker.isSpeaking {
                HoverIconButton(systemName: "stop.fill", size: 13, helpText: "Stop reading aloud") { desk.speaker.stop() }
            }
            HoverIconButton(systemName: "textformat.size.smaller", size: 14, helpText: "Smaller text") { textSize = max(13, textSize - 1) }
            HoverIconButton(systemName: "textformat.size.larger", size: 14, helpText: "Larger text") { textSize = min(30, textSize + 1) }
            HoverIconButton(systemName: "sidebar.right", size: 14, helpText: showsNotes ? "Hide the notes" : "Show the notes") { showsNotes.toggle() }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            HoverIconButton(systemName: "arrow.left", size: 13, helpText: "Previous chapter") { desk.turn(-1) }
                .disabled(desk.chapterIndex == 0)
            ProgressView(value: book.progress).controlSize(.small)
            Text(book.progress >= 0.995 ? "Finished" : "\(Int(book.progress * 100))%, about \(ReadingBook.duration(book.minutesLeft)) left")
                .font(AppTheme.Typography.captionSecondary)
                .monospacedDigit()
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .fixedSize()
            HoverIconButton(systemName: "arrow.right", size: 13, helpText: "Next chapter") { desk.turn(1) }
                .disabled(desk.chapterIndex + 1 >= desk.chapters.count)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, 6)
    }

    /// What can be done with the words selected.
    private var selectionBar: some View {
        HStack(spacing: 2) {
            BarButton(title: "Explain", symbol: "lightbulb") { answer { desk.explain($0, dataStore: dataStore, aiManager: aiManager) } }
            BarButton(title: "Translate", symbol: "character.bubble") { answer { desk.translate($0, dataStore: dataStore, aiManager: aiManager) } }
            BarButton(title: "Ask", symbol: "questionmark.bubble") {
                showsNotes = true
                isAsking = true
            }
            BarButton(title: "Highlight", symbol: "highlighter") { if let selection { desk.highlight(selection, in: dataStore) } }
            BarButton(title: "Copy", symbol: "doc.on.doc") {
                guard let selection else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(desk.words(at: selection), forType: .string)
            }
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }

    private func answer(_ start: (NSRange) -> Void) {
        guard let selection else { return }
        showsNotes = true
        start(selection)
    }

    // MARK: The notes beside it

    private var side: some View {
        VStack(spacing: 0) {
            HStack {
                Button { desk.catchUp(dataStore: dataStore, aiManager: aiManager) } label: { Label("The Story So Far", systemImage: "clock.arrow.circlepath") }
                    .help("A short reminder of what you’ve read, with nothing from further on")
                    .disabled(desk.pending != nil || book.reached == 0)
                Spacer()
                if !book.marks.isEmpty {
                    Menu {
                        SaveToNotesButton { book.marksAsPage() }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("More")
                }
            }
            .controlSize(.small)
            .padding(AppTheme.Spacing.md)
            Divider().overlay(AppTheme.Colors.divider)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        if book.marks.isEmpty, desk.pending == nil {
                            Text("Select a passage to have it explained, translated or highlighted, or ask about the book below. It’s all kept here.")
                                .font(AppTheme.Typography.callout)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                        ForEach(book.marks.sorted { $0.createdAt < $1.createdAt }) { mark in
                            MarkCard(mark: mark, step: nil, go: { desk.go(to: mark.start) }) { desk.remove(mark, in: dataStore) }
                        }
                        if let pending = desk.pending {
                            MarkCard(mark: pending, step: desk.step ?? "Thinking…", go: {}) { desk.putBack() }
                        }
                        if let failure = desk.failure {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.Colors.statusWarning)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(AppTheme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { scroll.scrollTo("end") }
                .onChange(of: book.marks.count) { scroll.scrollTo("end") }
                .onChange(of: desk.pending?.id) { scroll.scrollTo("end") }
            }
            Divider().overlay(AppTheme.Colors.divider)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                TextField("Ask about the book", text: $question, prompt: Text(selection == nil ? "Ask about it…" : "Ask about the passage…"), axis: .vertical)
                    .accessibilityLabel("Ask about the book")
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
                    .focused($isAsking)
                    .onSubmit(ask)
                Toggle("Only from what I’ve read", isOn: $isSoFar)
                    .toggleStyle(.checkbox)
                    .font(AppTheme.Typography.captionSecondary)
                    .help("Answers stop where you are, so they don’t give the end away")
            }
            .padding(AppTheme.Spacing.md)
        }
        .background(AppTheme.Colors.sidebarBackground)
        .onChange(of: desk.unanswered?.id) {
            // Not lost with the answer.
            if question.isEmpty, let asked = desk.unanswered?.question { question = asked }
        }
    }

    private func ask() {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, desk.pending == nil else { return }
        question = ""
        desk.ask(asked, about: selection, isSoFar: isSoFar, dataStore: dataStore, aiManager: aiManager)
    }
}

private struct BarButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isHovering ? AppTheme.Colors.hover : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// A passage and what was said about it.
private struct MarkCard: View {
    let mark: ReadingBook.Mark
    /// While it's being answered.
    let step: String?
    let go: () -> Void
    let remove: () -> Void
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(AppTheme.Typography.captionSecondary.weight(.semibold))
                    .foregroundStyle(mark.kind == .highlight ? AppTheme.Colors.statusWarning : AppTheme.Colors.accentPrimary)
                Spacer(minLength: 0)
                if step != nil {
                    Button("Stop", action: remove).controlSize(.mini)
                } else {
                    // Always there, so the keyboard and VoiceOver reach them.
                    HStack(spacing: 6) {
                        if !mark.answer.isEmpty {
                            HoverIconButton(systemName: "doc.on.doc", size: 11, helpText: "Copy the answer") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(mark.answer, forType: .string)
                            }
                        }
                        HoverIconButton(systemName: "trash", size: 11, helpText: "Delete", action: remove)
                    }
                    .opacity(isHovering ? 1 : 0.4)
                }
            }
            .frame(height: 18)
            if !mark.quote.isEmpty {
                Button(action: go) {
                    Text(mark.quote)
                        .font(.system(size: 12, design: .serif).italic())
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) { Capsule().fill(AppTheme.Colors.border).frame(width: 2).allowsHitTesting(false) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Go to it in the text")
            }
            if !mark.question.isEmpty {
                Text(mark.question).font(AppTheme.Typography.callout.weight(.medium)).textSelection(.enabled)
            }
            if !mark.answer.isEmpty {
                MessageMarkdownView(text: mark.answer)
                    .environment(\.messageTextSize, 13)
                    .environment(\.isTextArriving, step != nil)
            } else if let step {
                Text(step).font(AppTheme.Typography.callout).foregroundStyle(AppTheme.Colors.textTertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Colors.backgroundPrimary, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
        .onHover { isHovering = $0 }
    }

    private var title: String {
        switch mark.kind {
        case .highlight: "Highlight"
        case .explained: "Explained"
        case .translated: "Translated"
        case .asked: "Asked"
        case .recap: "The story so far"
        }
    }

    private var symbol: String {
        switch mark.kind {
        case .highlight: "highlighter"
        case .explained: "lightbulb"
        case .translated: "character.bubble"
        case .asked: "questionmark.bubble"
        case .recap: "clock.arrow.circlepath"
        }
    }
}

// MARK: - Ways in

/// File → Reader…
struct ReaderButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Reader…") { openWindow(id: ReaderView.windowID) }
            .keyboardShortcut("o", modifiers: [.command, .option])
    }
}

/// A document, taken to the Reader.
struct ReadInReaderButton: View {
    let document: KnowledgeDocument
    let then: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open in Reader") {
            ReadingDesk.shared.wanted.append(.init(document))
            openWindow(id: ReaderView.windowID)
            then()
        }
    }
}
