import AppKit
import SwiftUI

extension Notification.Name {
    /// ⌘K.
    static let showPalette = Notification.Name("LocalMind.showPalette")
    /// Shows an unsent `Conversation`, the note's object, in the front window.
    static let beginChat = Notification.Name("LocalMind.beginChat")
    /// Saves an unsent `Conversation`, the note's object, and has it answered.
    static let askInNewChat = Notification.Name("LocalMind.askInNewChat")
}

/// ⌘K: everything in the app by name. Going to another chat, a project, a
/// setting or a command each had a place of its own to look for it in.
struct CommandPaletteHost: ViewModifier {
    let dataStore: DataStore
    let generationService: ChatGenerationService
    @State private var isShown = false
    @FocusedValue(\.selectedConversationID) private var selectedID
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .overlay {
                if isShown {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.25)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture(perform: close)
                            .accessibilityHidden(true)
                        CommandPalette(
                            dataStore: dataStore, generationService: generationService,
                            conversation: dataStore.conversations.first { $0.id == selectedID }, close: close
                        )
                        .padding(.top, 72)
                    }
                    .transition(.opacity)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .askInNewChat)) { note in
                if let chat = note.object as? Conversation { ask(in: chat) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .showPalette)) { _ in
                // Not key: another window is in front, or a sheet over this one.
                guard controlActiveState == .key else { return }
                if isShown { close() } else { withAnimation(AppTheme.Animations.quick) { isShown = true } }
            }
    }

    private func ask(in chat: Conversation) {
        // Every window hears of it.
        guard !dataStore.conversations.contains(where: { $0.id == chat.id }) else { return }
        dataStore.saveConversation(chat)
        NotificationCenter.default.post(name: .openConversation, object: chat.id)
        generationService.start(conversationID: chat.id)
    }

    private func close() {
        withAnimation(AppTheme.Animations.quick) { isShown = false }
        // Back to the message box, once the search field is gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NotificationCenter.default.post(name: .keyboardIsFree, object: nil)
        }
    }
}

struct CommandPalette: View {
    let dataStore: DataStore
    let generationService: ChatGenerationService
    /// The chat behind it, for the commands about it. nil before its first
    /// message.
    let conversation: Conversation?
    let close: () -> Void

    @State private var query = ""
    @State private var items: [PaletteItem] = []
    @State private var shown: [PaletteItem] = []
    /// The chats found by their messages, not their name.
    @State private var foundInside: Set<String> = []
    @State private var highlighted = 0
    /// Where the pointer was as the list last changed or scrolled. A row that
    /// comes to lie under it isn't being pointed at, and Return would open it
    /// in place of the best find.
    @State private var restingPointer = NSEvent.mouseLocation
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystem = false
    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .accessibilityHidden(true)
                TextField("Go to a chat, do something, or ask…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .focused($isFocused)
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
                    .onSubmit { if shown.indices.contains(highlighted) { run(shown[highlighted]) } }
            }
            .padding(AppTheme.Spacing.lg)

            Divider().overlay(AppTheme.Colors.divider)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                            PaletteRow(item: item, isHighlighted: index == highlighted) { run(item) }
                                .id(item.id)
                                .onHover { isOver in
                                    if isOver, NSEvent.mouseLocation != restingPointer { highlighted = index }
                                }
                        }
                    }
                    .padding(AppTheme.Spacing.sm)
                }
                .onChange(of: highlighted) { _, index in
                    if shown.indices.contains(index) { proxy.scrollTo(shown[index].id) }
                }
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 600)
        .background(AppTheme.Colors.backgroundPrimary)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .modifier(SearchResultKeys(isOn: isFocused && !shown.isEmpty) { step in
            restingPointer = NSEvent.mouseLocation
            highlighted = min(max(highlighted + step, 0), shown.count - 1)
        })
        .onChange(of: query) { _, _ in search() }
        .onAppear {
            items = commands + chats + notes + made + places + documents + settings
            search()
        }
        .task {
            // The message box has the keyboard still as this appears.
            isFocused = true
            try? await Task.sleep(for: .milliseconds(150))
            isFocused = true
        }
    }

    // MARK: - What there is

    private func search() {
        highlighted = 0
        restingPointer = NSEvent.mouseLocation
        foundInside = []
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else {
            // Not those put away in the archive, which only a search finds.
            let recent = dataStore.conversationsForActiveProfile().filter { $0.id != conversation?.id }
            shown = recent.prefix(5).map { Self.item(for: $0) } + commands
            return
        }
        var found = PaletteSearch.results(for: asked, in: items)
        // Then the chats that have it in a message.
        if PaletteSearch.looksInsideChats(for: asked) {
            let titled = Set(found.map(\.id))
            let inside = dataStore.searchConversations(query: asked)
                .filter { $0.id != conversation?.id }
                .map { Self.item(for: $0) }.filter { !titled.contains($0.id) }.prefix(5)
            foundInside = Set(inside.map(\.id))
            found += inside
        }
        // Last, so Return on a long question that matches nothing asks it.
        found.append(PaletteItem(id: Self.askID, kind: .command, title: "Ask \u{201C}\(asked)\u{201D}", symbol: "sparkles"))
        if let result = PaletteSearch.workedOut(asked) {
            found.insert(PaletteItem(id: Self.resultID, kind: .command, title: result, symbol: "equal.circle", shortcut: "Copy"), at: 0)
        }
        shown = found
    }

    private static let askID = "ask"
    private static let resultID = "result"

    private nonisolated static func item(for chat: Conversation) -> PaletteItem {
        PaletteItem(id: "chat." + chat.id.uuidString, kind: .chat, title: chat.title, emoji: chat.displayEmoji)
    }

    private var chats: [PaletteItem] {
        dataStore.conversationsForActiveProfile(includeArchived: true).filter { $0.id != conversation?.id }.map { Self.item(for: $0) }
    }

    private func command(_ id: String, _ title: String, _ symbol: String, _ shortcut: String? = nil, words: String = "") -> PaletteItem {
        PaletteItem(id: id, kind: .command, title: title, words: words, symbol: symbol, shortcut: shortcut)
    }

    private var commands: [PaletteItem] {
        var all = [
            command("new", "New Chat", "square.and.pencil", "⌘N", words: "conversation start"),
            command("temporary", "New Temporary Chat", "hourglass", "⌥⌘N", words: "incognito private"),
            command("documents", "Your Documents", "books.vertical", "⇧⌘D", words: "knowledge base files library add"),
            command("bookmarks", "Bookmarks", "bookmark", "⇧⌘B", words: "saved answers starred favorites kept"),
            command("study", "Study", "rectangle.on.rectangle.angled", "⇧⌘Y", words: "flashcards quiz learn cards decks exam"),
            command("slides", "Slides", "rectangle.on.rectangle", "⌥⌘P", words: "presentation powerpoint keynote pptx talk deck"),
            command("report", "Write a Report", "doc.richtext", "⌥⌘E", words: "essay paper long document research write article"),
            command("translate", "Translate", "translate", "⌥⌘L", words: "translation language translator text file"),
            command("practice", "Practice a Conversation", "theatermasks", words: "practise roleplay interview language speak negotiation exam rehearse"),
            command("today", "Today", "sun.max", "⌥⌘Y", words: "calendar agenda events reminders day briefing appointments schedule meetings"),
            command("plans", "Plans", "checklist", "⌥⌘S", words: "goal steps tasks deadline project todo planner schedule"),
            command("apps", "Mini Apps", "square.grid.2x2", "⌥⌘U", words: "make build own calculator timer tracker game widget page html"),
            command("letter", "Write an Email or Letter", "square.and.pencil", "⌥⌘K", words: "compose reply answer mail message post speech draft"),
            command("proofread", "Proofread", "text.badge.checkmark", "⌥⌘G", words: "correct spelling grammar mistakes typos rewrite clearer shorter formal text"),
            command("podcast", "Podcasts", "headphones", "⌥⌘A", words: "listen audio voices talk conversation sound overview"),
            command("notes", "Notes", "note.text", "⌥⌘J", words: "write jot memo journal text notebook"),
            command("reader", "Reader", "book", "⌥⌘O", words: "read book epub article paper explain highlight summary"),
            command("tables", "Tables", "tablecells", "⌥⌘B", words: "spreadsheet excel csv data sum total average pivot chart bank statement"),
            command("mindmap", "Mind Maps", "point.3.connected.trianglepath.dotted", "⌥⌘I", words: "brainstorm ideas branches outline concept diagram"),
            command("compare", "Compare Documents", "doc.on.doc", words: "diff changes versions redline contract difference"),
            command("search", "Search All Chats", "text.magnifyingglass", "⌥⌘F", words: "find messages history"),
            command("focus", "Focus Timer", "timer", "⇧⌘F", words: "pomodoro concentrate"),
            command("appearance", colorScheme == .dark ? "Switch to Light" : "Switch to Dark",
                    colorScheme == .dark ? "sun.max" : "moon", words: "theme appearance mode night day"),
            command("sidebar", "Show or Hide Sidebar", "sidebar.left", "⌃⌘S", words: "toggle"),
            command("features", "What LocalMind Can Do", "sparkles", words: "help new features tour discover"),
            command("settings", "Settings", "gear", "⌘,", words: "preferences options")
        ]
        if MeetingRecorder.isOffered {
            all.insert(command("record", "Record a Meeting or Voice Note", "record.circle", "⌥⌘R",
                               words: "microphone transcribe transcript lecture memo notes minutes"), at: 2)
        }
        if let conversation {
            let hasPageOpen = OpenPages.shared.chats.contains(conversation.id)
            var about = [
                command("page", hasPageOpen ? "Close the Page Beside This Chat" : "Open a Page Beside This Chat",
                        "rectangle.righthalf.inset.filled", words: "canvas write document edit text"),
                command("rename", "Rename This Chat", "pencil", words: "title"),
                command("pin", conversation.isPinned ? "Unpin This Chat" : "Pin This Chat", conversation.isPinned ? "pin.slash" : "pin"),
                command("archive", conversation.isArchived ? "Unarchive This Chat" : "Archive This Chat", "archivebox"),
                command("duplicate", "Duplicate This Chat", "plus.square.on.square", words: "copy"),
                command("export.pdf", "Export This Chat as PDF", "doc.richtext", words: "save share"),
                command("export.word", "Export This Chat as Word", "doc", words: "save share docx"),
                command("export.markdown", "Export This Chat as Markdown", "doc.text", words: "save share md"),
                command("delete", "Delete This Chat\u{2026}", "trash", words: "remove")
            ]
            if conversation.isTemporary {
                about.insert(command("keep", "Keep This Chat", "hourglass", words: "save temporary"), at: 0)
            }
            all.insert(contentsOf: about, at: 2)
        }
        return all
    }

    private var places: [PaletteItem] {
        dataStore.projectsForActiveProfile.map {
            PaletteItem(id: "project." + $0.id.uuidString, kind: .project, title: $0.name, emoji: $0.emoji)
        } + dataStore.agents.map {
            PaletteItem(id: "agent." + $0.id.uuidString, kind: .agent, title: $0.name, words: $0.tagline, emoji: $0.emoji)
        } + dataStore.customTools.map {
            PaletteItem(id: "tool." + $0.id, kind: .tool, title: $0.name, symbol: $0.icon)
        } + dataStore.miniAppsForActiveProfile.map { Self.item(for: $0) }
    }

    private static func item(for app: MiniApp) -> PaletteItem {
        guard let emoji = app.emoji else {
            return PaletteItem(id: "app." + app.id.uuidString, kind: .app, title: app.name, symbol: "square.grid.2x2")
        }
        return PaletteItem(id: "app." + app.id.uuidString, kind: .app, title: app.name, emoji: emoji)
    }

    private var notes: [PaletteItem] {
        dataStore.notesForActiveProfile.map {
            PaletteItem(id: "note." + $0.id.uuidString, kind: .note, title: $0.title, symbol: "note.text")
        }
    }

    /// From the Reader, Study, Slides, Podcasts and Mind Maps.
    private var made: [PaletteItem] {
        func items(_ kind: PaletteItem.Kind, _ symbol: String, _ all: [(id: UUID, title: String)]) -> [PaletteItem] {
            all.map { PaletteItem(id: "made." + $0.id.uuidString, kind: kind, title: $0.title, symbol: symbol) }
        }
        return items(.book, "book", dataStore.readingBooksForActiveProfile.map { ($0.id, $0.title) })
            + items(.deck, "rectangle.on.rectangle.angled", dataStore.decksForActiveProfile.map { ($0.id, $0.title) })
            + items(.slides, "rectangle.on.rectangle", dataStore.presentationsForActiveProfile.map { ($0.id, $0.title) })
            + items(.podcast, "headphones", dataStore.podcastsForActiveProfile.map { ($0.id, $0.title) })
            + items(.mindMap, "point.3.connected.trianglepath.dotted", dataStore.mindMapsForActiveProfile.map { ($0.id, $0.title) })
    }

    private var documents: [PaletteItem] {
        guard KnowledgeBaseStore.shared.isAvailable else { return [] }
        return KnowledgeBaseStore.shared.documents.map {
            PaletteItem(id: "document." + $0.id.uuidString, kind: .document, title: $0.name, symbol: "doc.text")
        }
    }

    private var settings: [PaletteItem] {
        SettingsView.SettingsTab.allCases.map {
            PaletteItem(id: "settings." + $0.rawValue, kind: .setting, title: $0.rawValue, words: "settings", symbol: $0.icon)
        }
    }

    // MARK: - Doing it

    private func post(_ name: Notification.Name, _ object: Any? = nil) {
        NotificationCenter.default.post(name: name, object: object)
    }

    private func begin(_ chat: Conversation) { post(.beginChat, chat) }

    private func run(_ item: PaletteItem) {
        close()
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // What the rows are about, after the kind's own name in the ID.
        let subject = item.id.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
        let subjectID = UUID(uuidString: subject)
        switch item.kind {
        case .chat:
            guard let subjectID else { return }
            // It opens at the words, as one found in the sidebar does.
            if foundInside.contains(item.id) { PendingChatFind.queries[subjectID] = asked }
            post(.openConversation, subjectID)
        case .project:
            if let subjectID { begin(SidebarSelection.project(subjectID).newConversation()) }
        case .tool:
            begin(SidebarSelection.customTool(subject).newConversation())
        case .agent:
            guard let agent = dataStore.agent(withID: subjectID) else { return }
            var chat = SidebarSelection.chat.newConversation()
            chat.agentID = agent.id
            chat.emoji = agent.emoji
            begin(chat)
        case .app:
            if let subjectID { openWindow(id: MiniAppView.windowID, value: subjectID) }
        case .note:
            if let subjectID { post(.openNote, subjectID) }
        case .book:
            guard let book = dataStore.readingBooks.first(where: { $0.id == subjectID }) else { return }
            ReadingDesk.shared.open(book, in: dataStore)
            openWindow(id: ReaderView.windowID)
        case .deck:
            NotificationCenter.default.post(name: .showStudy, object: subjectID, userInfo: ["chosen": true])
        case .slides:
            NotificationCenter.default.post(name: .showSlides, object: subjectID, userInfo: ["chosen": true])
        case .podcast:
            PodcastMaker.shared.chosenID = subjectID
            openWindow(id: PodcastsView.windowID)
        case .mindMap:
            MindMapMaker.shared.chosenID = subjectID
            openWindow(id: MindMapsView.windowID)
        case .document:
            openDocument(subjectID)
        case .setting:
            UserDefaults.standard.set(subject, forKey: SettingsView.deepLinkTabKey)
            openSettings()
        case .command:
            runCommand(item.id, asked: asked)
        }
    }

    private func runCommand(_ id: String, asked: String) {
        switch id {
        case Self.askID:
            let chat = dataStore.newChat(asking: asked)
            dataStore.saveConversation(chat)
            post(.openConversation, chat.id)
            generationService.start(conversationID: chat.id)
        case Self.resultID:
            guard let result = PaletteSearch.workedOut(asked) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(PaletteSearch.answer(in: result), forType: .string)
        case "new": FrontWindow.startNewChat()
        case "temporary":
            FrontWindow.nextChatIsTemporary = true
            FrontWindow.startNewChat()
        case "documents": post(.showDocuments)
        case "bookmarks": post(.showBookmarks)
        case "study": post(.showStudy)
        case "slides": post(.showSlides)
        case "report": post(.writeReport)
        case "practice": post(.practice)
        case "features": post(.showFeatures)
        case "record": post(.recordMeeting)
        case "search": post(.searchChats)
        case "translate": openWindow(id: TranslateView.windowID)
        case "today": openWindow(id: TodayView.windowID)
        case "plans": openWindow(id: PlansView.windowID)
        case "apps": openWindow(id: MiniAppsView.windowID)
        case "letter": openWindow(id: LetterView.windowID)
        case "proofread": openWindow(id: ProofreadView.windowID)
        case "podcast": openWindow(id: PodcastsView.windowID)
        case "notes": openWindow(id: NotesView.windowID)
        case "reader": openWindow(id: ReaderView.windowID)
        case "tables": openWindow(id: TablesView.windowID)
        case "mindmap": openWindow(id: MindMapsView.windowID)
        case "compare": openWindow(id: CompareDocumentsView.windowID)
        case "focus": openWindow(id: "focus-timer")
        case "sidebar": post(.toggleAppSidebar)
        case "settings": openSettings()
        case "appearance":
            let values = AppAppearance.opposite(of: colorScheme).storedValues(currentDarkMode: isDarkMode)
            matchSystem = values.matchSystem
            isDarkMode = values.isDarkMode
        case "page": if let conversation { OpenPages.shared.chats.formSymmetricDifference([conversation.id]) }
        case "keep": if let conversation { dataStore.keepConversation(conversation) }
        case "delete": if let conversation { post(.deleteConversation, conversation.id) }
        case "rename": post(.renameConversation)
        case "pin": if let conversation { dataStore.togglePin(conversation) }
        case "archive": if let conversation { dataStore.toggleArchive(conversation) }
        case "duplicate":
            if let conversation { post(.openConversation, dataStore.duplicateConversation(conversation).id) }
        case "export.pdf", "export.word", "export.markdown":
            post(.exportConversation, String(id.dropFirst("export.".count)))
        default: break
        }
    }

    /// A new chat with the document attached. One whose file is gone, or that
    /// came from the web, is shown in Your Documents instead.
    private func openDocument(_ id: UUID?) {
        guard let path = KnowledgeBaseStore.shared.documents.first(where: { $0.id == id })?.sourcePath,
              FileManager.default.isReadableFile(atPath: path) else { return post(.showDocuments) }
        FrontWindow.open(URL(fileURLWithPath: path))
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isHighlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppTheme.Spacing.md) {
                Group {
                    if let emoji = item.emoji {
                        Text(emoji)
                    } else {
                        Image(systemName: item.symbol ?? "circle")
                            .foregroundStyle(isHighlighted ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary)
                    }
                }
                .font(.system(size: 14))
                .frame(width: 22)
                .accessibilityHidden(true)

                Text(item.title)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: AppTheme.Spacing.md)
                Text(item.shortcut ?? item.kind.label)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(isHighlighted ? AppTheme.Colors.accentPrimary.opacity(0.14) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.kind.label.isEmpty ? item.title : "\(item.kind.label): \(item.title)")
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}
