import SwiftUI

extension Notification.Name {
    /// Shows the note whose id is the object.
    static let openNote = Notification.Name("LocalMind.openNote")
}

/// The Notes window: one's own notes, with the model at hand to write along.
struct NotesView: View {
    static let windowID = "notes"

    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var desk = NotesDesk.shared
    @State private var openID: UUID?
    @State private var search = ""
    @State private var pendingDeletion: Note?
    @AppStorage("lastOpenNote") private var lastOpen = ""

    private var shown: [Note] { Note.shown(dataStore.notesForActiveProfile, search: search) }
    private var opened: Note? { dataStore.notesForActiveProfile.first { $0.id == openID } }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 230)
            Divider().overlay(AppTheme.Colors.divider)
            if let opened {
                NoteEditor(note: opened, dataStore: dataStore, aiManager: aiManager) { pendingDeletion = opened }
                    .id(opened.id)
            } else {
                ContentUnavailableView {
                    Label("Your notes", systemImage: "note.text")
                } description: {
                    Text("Write by hand, or ask for a text and change it together. Notes stay on this Mac, and chats can answer from the ones you choose.")
                } actions: {
                    Button("New Note") { add("") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            // The one open last may be gone, or another profile's.
            openID = dataStore.notesForActiveProfile.first { $0.id.uuidString == lastOpen }?.id ?? shown.first?.id
            showWanted()
        }
        .onChange(of: openID) { lastOpen = openID?.uuidString ?? "" }
        .onChange(of: desk.wanted) { showWanted() }
        .onChange(of: desk.wantedText) { showWanted() }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { note in
            Button("Delete", role: .destructive) { delete(note) }
        } message: { _ in
            Text("The note is gone for good.")
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Find", text: $search, prompt: Text("Find in notes"))
                    .textFieldStyle(.roundedBorder)
                HoverIconButton(systemName: "square.and.pencil", size: 15, helpText: "New note (⌘N)") { add("") }
                    .keyboardShortcut("n", modifiers: .command)
            }
            .padding(AppTheme.Spacing.md)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shown) { note in
                        NoteRow(note: note, isOpen: note.id == openID) { openID = note.id }
                            .contextMenu {
                                Button(note.isPinned ? "Unpin" : "Pin") {
                                    var changed = note
                                    changed.isPinned.toggle()
                                    dataStore.saveNote(changed)
                                }
                                Button("Delete…", role: .destructive) { pendingDeletion = note }
                            }
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.sm)
            }
            if shown.isEmpty, !search.isEmpty {
                Text("No note has that.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .padding(AppTheme.Spacing.lg)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
    }

    private func showWanted() {
        if let text = desk.wantedText {
            desk.wantedText = nil
            add(text)
        }
        if let id = desk.wanted {
            desk.wanted = nil
            search = ""
            openID = id
        }
    }

    private func add(_ text: String) {
        // The one that's open is new and empty already.
        if text.isEmpty, let opened, opened.page.text.isEmpty { return }
        let note = Note(page: WritingPage(text: text))
        search = ""
        dataStore.saveNote(note)
        openID = note.id
    }

    private func delete(_ note: Note) {
        if openID == note.id {
            let notes = shown
            let place = notes.firstIndex { $0.id == note.id } ?? 0
            openID = notes.indices.contains(place + 1) ? notes[place + 1].id : place > 0 ? notes[place - 1].id : nil
        }
        dataStore.deleteNote(note)
    }
}

private struct NoteRow: View {
    let note: Note
    let isOpen: Bool
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(note.title).font(AppTheme.Typography.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if NotesDesk.shared.document(of: note) != nil {
                        Image(systemName: "books.vertical").help("Chats can answer from it")
                    }
                    if note.isPinned { Image(systemName: "pin.fill").help("Pinned") }
                }
                .imageScale(.small)
                Text("\(note.updatedAt.formatted(.dateTime.day().month()))  \(note.snippet)")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOpen ? AppTheme.Colors.accentPrimary.opacity(0.14) : isHovering ? AppTheme.Colors.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(note.title)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

private struct NoteEditor: View {
    let note: Note
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let delete: () -> Void

    @State private var page: WritingPage
    @State private var saving: Task<Void, Never>?
    @State private var desk = NotesDesk.shared

    init(note: Note, dataStore: DataStore, aiManager: AIServiceManager, delete: @escaping () -> Void) {
        self.note = note
        self.dataStore = dataStore
        self.aiManager = aiManager
        self.delete = delete
        _page = State(initialValue: note.page)
    }

    var body: some View {
        VStack(spacing: 0) {
            PageEditor(page: $page, title: Note(page: page).title, aiManager: aiManager) {
                library
                menu
            }
            if let failure = desk.failure {
                Text(failure)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .padding(.bottom, AppTheme.Spacing.md)
            }
        }
        .onChange(of: page) {
            saving?.cancel()
            saving = Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { save() }
            }
        }
        .onDisappear {
            save()
            desk.failure = nil
            // One that was never written in isn't kept.
            if page.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !page.canUndo,
               let stored = dataStore.notes.first(where: { $0.id == note.id }) { dataStore.deleteNote(stored) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in save() }
    }

    @ViewBuilder
    private var library: some View {
        if desk.reading.contains(note.id) {
            ProgressView().controlSize(.mini).frame(width: 22).help("Reading it into your documents")
        } else {
            let isIn = desk.document(of: note) != nil
            HoverIconButton(
                systemName: isIn ? "books.vertical.fill" : "books.vertical", size: 14,
                baseColor: isIn ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary,
                hoverColor: isIn ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textPrimary,
                helpText: isIn ? "Keep this note out of chats" : "Let chats answer from this note"
            ) {
                save()
                guard let stored = dataStore.notes.first(where: { $0.id == note.id }) else { return }
                desk.setInDocuments(!isIn, stored, dataStore: dataStore)
            }
            .disabled(page.text.isEmpty && !isIn)
        }
    }

    @Environment(\.showToDos) private var showToDos

    private var menu: some View {
        Menu {
            Group {
                ProofreadTextButton { page.text }
                TranslateTextButton { page.text }
                MakePodcastButton { (note.title, page.text) }
                MakeMindMapButton { (note.title, page.text) }
                Button("Make Flashcards") {
                    StudyMaker.shared.make(Note(page: page).title, from: page.text, dataStore: dataStore, aiManager: aiManager)
                    FrontWindow.send(.showStudy)
                }
                .disabled(page.text.isEmpty || StudyMaker.shared.making != nil)
                Button("Make Slides") {
                    SlideMaker.shared.make(Note(page: page).title, from: page.text, dataStore: dataStore, aiManager: aiManager)
                    FrontWindow.send(.showSlides)
                }
                .disabled(page.text.isEmpty || SlideMaker.shared.making != nil)
                if let showToDos { Button("Add to Reminders…") { showToDos(page.text) } }
            }
            .labelStyle(.titleOnly)
            .disabled(page.text.isEmpty)
            Divider()
            Button(note.isPinned ? "Unpin" : "Pin") {
                save()
                guard var changed = dataStore.notes.first(where: { $0.id == note.id }) else { return }
                changed.isPinned.toggle()
                dataStore.saveNote(changed)
            }
            Button("Delete…", role: .destructive, action: delete)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(AppTheme.Colors.textTertiary)
        .accessibilityLabel("More")
    }

    private func save() {
        saving?.cancel()
        saving = nil
        guard var changed = dataStore.notes.first(where: { $0.id == note.id }), changed.page != page else { return }
        let isText = changed.page.text != page.text
        changed.page = page
        if isText { changed.updatedAt = Date() }
        dataStore.saveNote(changed)
        if isText { desk.noteChanged(note.id, in: dataStore) }
    }
}

/// Opens a note from a link, and reads the ones changed before quitting.
struct NotesReceiver: ViewModifier {
    let dataStore: DataStore
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .openNote)) { note in
                guard let id = note.object as? UUID, dataStore.notesForActiveProfile.contains(where: { $0.id == id }) else { return }
                NotesDesk.shared.wanted = id
                openWindow(id: NotesView.windowID)
            }
            .task {
                AppWindows.open = { openWindow(id: $0) }
                NotesDesk.shared.catchUp(dataStore)
            }
    }
}

/// Opens a window from where there's no view to do it, such as the Services
/// menu, also once the last chat window is closed.
enum AppWindows {
    static var open: (String) -> Void = { _ in }
}

/// File → Notes…
struct NotesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Notes…") { openWindow(id: NotesView.windowID) }
            .keyboardShortcut("j", modifiers: [.command, .option])
    }
}

/// Makes a note of an answer, from its menu.
struct SaveToNotesButton: View {
    let text: () -> String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            NotesDesk.shared.wantedText = text()
            openWindow(id: NotesView.windowID)
        } label: {
            Label("Save to Notes", systemImage: "note.text.badge.plus")
        }
    }
}
