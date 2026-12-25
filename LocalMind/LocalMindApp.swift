//
//  LocalMindApp.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import AppKit
import SwiftUI
import UserNotifications

extension Notification.Name {
    /// Chat → Quote Selection, for the chat in the key window.
    static let quoteSelection = Notification.Name("LocalMind.quoteSelection")
    /// Posted by ProfileStore with the deleted profile's UUID as the object,
    /// so what that profile owned elsewhere (its automations) goes too.
    static let profileDeleted = Notification.Name("LocalMind.profileDeleted")
    /// Posted by ProfileStore with the UUID of a profile that has just
    /// stopped being the signed-in one (sign-out or a switch).
    static let profileSignedOut = Notification.Name("LocalMind.profileSignedOut")
    /// Posted by the ⌘N menu command; ContentView starts a fresh conversation.
    static let newConversation = Notification.Name("LocalMind.newConversation")
    /// Posted with a conversation UUID as the object; ContentView selects it.
    /// Used by the Agent Team panel's "Open as chat" to hand off a saved run.
    static let openConversation = Notification.Name("LocalMind.openConversation")
    /// Posted with a conversation UUID when it's opened from a sidebar
    /// search; its chat starts Find on the words in `PendingChatFind`.
    static let findInConversation = Notification.Name("LocalMind.findInConversation")
    /// Posted by ⌘W in the tabbed layout; ContentView closes the active tab.
    static let closeCurrentTab = Notification.Name("LocalMind.closeCurrentTab")
    /// Posted by ⇧⌘T; ContentView reopens the most recently closed tab.
    static let reopenClosedTab = Notification.Name("LocalMind.reopenClosedTab")
    /// Posted by ⌥⌘F; the front window's sidebar opens its search field.
    static let searchChats = Notification.Name("LocalMind.searchChats")
    /// Posted by ⌃Tab (object 1) and ⇧⌃Tab (object -1); ContentView shows
    /// the next or previous tab.
    static let selectAdjacentTab = Notification.Name("LocalMind.selectAdjacentTab")
    /// ⌘1…⌘9: the tab at that place, the object its number.
    static let selectTabNumber = Notification.Name("LocalMind.selectTabNumber")
    /// View → Toggle Sidebar: widens or narrows the sidebar, or opens or
    /// closes the tabbed layout's drawer.
    static let toggleAppSidebar = Notification.Name("LocalMind.toggleAppSidebar")
    /// Posted by ⌘T; ContentView raises the searchable conversation picker.
    static let showTabPicker = Notification.Name("LocalMind.showTabPicker")
    /// Posted by ⇧⌘D; the key window opens Your Documents.
    static let showDocuments = Notification.Name("LocalMind.showDocuments")
    /// Posted when the floating bubble is summoned, so its field takes focus.
    static let bubbleDidShow = Notification.Name("LocalMind.bubbleDidShow")
    /// Posted by File → Print…; the chat in the key window prints itself.
    static let printConversation = Notification.Name("LocalMind.printConversation")
    /// Posted by Chat → Rename…; the chat in the key window asks for a name.
    static let renameConversation = Notification.Name("LocalMind.renameConversation")
    /// Posted by Chat → Delete…; the object is the chat's id. The front
    /// window asks before deleting it.
    static let deleteConversation = Notification.Name("LocalMind.deleteConversation")
    /// Posted by File → Export As; the object is the format's raw value.
    static let exportConversation = Notification.Name("LocalMind.exportConversation")
}

/// The chat the focused window shows, for the Chat menu.
struct SelectedConversationKey: FocusedValueKey {
    typealias Value = UUID
}

extension FocusedValues {
    var selectedConversationID: UUID? {
        get { self[SelectedConversationKey.self] }
        set { self[SelectedConversationKey.self] = newValue }
    }
}

/// The Chat menu: what a chat's right-click menu in the sidebar offers, for
/// the chat the front window shows, so it's there without the sidebar.
struct ChatCommands: Commands {
    let dataStore: DataStore
    let generationService: ChatGenerationService
    @FocusedValue(\.selectedConversationID) private var selectedID
    @Environment(\.openSettings) private var openSettings

    private func exportButton(_ title: String, format: String) -> some View {
        Button(title) {
            NotificationCenter.default.post(name: .exportConversation, object: format)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The chat as saved; a new chat not yet sent has nothing to act on.
    private var conversation: Conversation? {
        guard let selectedID else { return nil }
        return dataStore.conversations.first { $0.id == selectedID }
    }

    var body: some Commands {
        // File → Export As, the chat's export menu for the front window.
        CommandGroup(before: .printItem) {
            Button("Import Chats…") {
                UserDefaults.standard.set(SettingsView.SettingsTab.data.rawValue, forKey: SettingsView.deepLinkTabKey)
                openSettings()
            }
            Menu("Export As") {
                exportButton("Markdown (.md)…", format: "markdown")
                exportButton("Plain Text (.txt)…", format: "plainText")
                exportButton("HTML (.html)…", format: "html")
                exportButton("Word (.docx)…", format: "word")
                exportButton("PDF (.pdf)…", format: "pdf")
                exportButton("JSON (.json)…", format: "json")
            }
            .disabled(conversation?.messages.isEmpty ?? true)
            Divider()
        }

        CommandMenu("Chat") {
            let conversation = conversation
            Button("Rename…") {
                NotificationCenter.default.post(name: .renameConversation, object: nil)
            }
            .disabled(conversation == nil)

            if let conversation, conversation.isTemporary {
                Button("Keep This Chat") { dataStore.keepConversation(conversation) }
            }

            Button(conversation?.isPinned == true ? "Unpin" : "Pin") {
                if let conversation { dataStore.togglePin(conversation) }
            }
            .disabled(conversation == nil)

            Button(conversation?.isArchived == true ? "Unarchive" : "Archive") {
                if let conversation { dataStore.toggleArchive(conversation) }
            }
            .disabled(conversation == nil)

            MoveMenu(chats: conversation.map { [$0] } ?? [], dataStore: dataStore)

            Divider()

            Button("Quote Selection in Reply") {
                NotificationCenter.default.post(name: .quoteSelection, object: nil)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(conversation?.messages.isEmpty ?? true)

            Button("Duplicate") {
                guard let conversation else { return }
                let copy = dataStore.duplicateConversation(conversation)
                NotificationCenter.default.post(name: .openConversation, object: copy.id)
            }
            .disabled(conversation == nil)

            Button("Copy Link") {
                guard let conversation else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ConversationLink.url(for: conversation.id).absoluteString, forType: .string)
            }
            .disabled(conversation == nil)

            // The whole chat, to paste into a note or a message: as the
            // Markdown and plain-text exports write it.
            Menu("Copy Chat") {
                Button("As Markdown") {
                    guard let conversation else { return }
                    copy(ConversationExport.markdown(title: conversation.title, messages: conversation.messages))
                }
                Button("As Plain Text") {
                    guard let conversation else { return }
                    copy(ConversationExport.plainText(title: conversation.title, messages: conversation.messages))
                }
            }
            .disabled(conversation?.messages.isEmpty ?? true)

            Divider()

            // No ⌘⌫: in the message box that deletes to the start of the line.
            Button("Delete\u{2026}") {
                guard let conversation else { return }
                NotificationCenter.default.post(name: .deleteConversation, object: conversation.id)
            }
            .disabled(conversation == nil)

            Divider()

            // Several automations can land at once; one click clears them.
            // Only the signed-in profile's chats.
            Button("Mark All as Read") {
                let mine = Set(dataStore.conversationsForActiveProfile(includeArchived: true).map(\.id))
                generationService.markAllSeen(mine)
            }
        }
    }
}

/// App-wide setup that the main window's onAppear performs on the first
/// window only.
enum AppLaunch {
    static var didRunSetup = false
}

/// File → New Window. A view of its own, for `openWindow`: the app's
/// `.commands` closure has no environment. Replacing `.newItem` removes
/// AppKit's own, and the app, which carries on in the menu bar after its last
/// window closes, then had no way to open one.
struct NewWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Window") { openWindow(id: "main") }
            .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}

/// Window → Focus Timer. Its own `Commands` type, also for `openWindow`.
struct FocusTimerCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowList) {
            Button("Focus Timer") {
                openWindow(id: "focus-timer")
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
        }
    }
}

/// Receives "Ask LocalMind" from the system Services menu (selected text in
/// any app). Registered as `NSApp.servicesProvider`; the NSMessage in
/// Config/Info.plist maps to `askLocalMind:userData:error:`.
final class ServicesProvider: NSObject {
    var onAsk: ((String) -> Void)?
    var onSaveNote: ((String) -> Void)?
    var onReply: ((String) -> Void)?
    var onProofread: ((String) -> Void)?
    var onSummarize: ((String) -> Void)?
    var onSummarizeFiles: (([URL]) -> Void)?
    var onRewrite: ((String, TextRewrite) async throws -> String)?
    private let rewriter = TextRewriteRunner()

    @objc func askLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = Self.selectedText(on: pasteboard) else { return }
        onAsk?(text)
    }

    @objc func saveToLocalMindNotes(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = Self.selectedText(on: pasteboard) else { return }
        onSaveNote?(text)
    }

    /// The message to answer, in the Write window.
    @objc func replyWithLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = Self.selectedText(on: pasteboard) else { return }
        onReply?(text)
    }

    @objc func proofreadInLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = Self.selectedText(on: pasteboard) else { return }
        onProofread?(text)
    }

    /// "Summarize with LocalMind": the selection goes in as a file, folded,
    /// with a request to summarize it. Files selected in the Finder go the
    /// same way.
    @objc func summarizeWithLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        // Files first: beside them the Finder puts their names, as text.
        let files = Self.selectedFiles(on: pasteboard)
        if !files.isEmpty {
            onSummarizeFiles?(files)
        } else if let text = Self.selectedText(on: pasteboard) {
            onSummarize?(text)
        }
    }

    /// "Correct Spelling and Grammar with LocalMind": the selection is
    /// replaced by what's put on the pasteboard, and undone with ⌘Z there.
    @objc func correctWithLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        replace(on: pasteboard, by: .correct, error: error)
    }

    @objc func rewriteWithLocalMind(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        replace(on: pasteboard, by: .clearer, error: error)
    }

    private func replace(on pasteboard: NSPasteboard, by rewrite: TextRewrite, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let formatted = FormattedRewrite.selected(on: pasteboard)
        // As it was selected, with the spaces at its ends.
        let selected = formatted.map(FormattedRewrite.words)
            ?? (Self.selectedText(on: pasteboard) == nil ? nil : pasteboard.string(forType: .string))
        let onRewrite = onRewrite
        let result = rewriter.run(rewrite) {
            guard let selected, !selected.allSatisfy(\.isWhitespace) else { throw TextRewriteError.nothingSelected }
            guard let onRewrite else { throw TextRewriteError.notSignedIn }
            return try await onRewrite(selected, rewrite)
        }
        switch result {
        case .success(let text):
            pasteboard.clearContents()
            if let formatted { FormattedRewrite.write(FormattedRewrite.applying(text, to: formatted), to: pasteboard) }
            pasteboard.setString(text, forType: .string)
        case .failure(let problem):
            // With nothing to take from it, the other app leaves its text
            // alone. It doesn't mind the error: the selection still there was
            // put back as plain text, without its bold words.
            pasteboard.clearContents()
            error.pointee = problem.localizedDescription as NSString
        }
    }

    static func selectedFiles(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private static func selectedText(on pasteboard: NSPasteboard) -> String? {
        guard let text = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    /// The message a summary request sends, and the chat's title: the start
    /// of the selection, since "Summarize this" would name every such chat.
    nonisolated static func summaryRequest(for text: String) -> (prompt: String, title: String) {
        let prompt = ComposerAttachment.message(
            text: "Summarize this.",
            attachments: [ComposerAttachment(name: "Selected text", fullText: text)]
        )
        let title = "Summary: " + (Conversation.provisionalTitle(from: text) ?? "selected text")
        return (prompt, title)
    }
}

@main
struct LocalMindApp: App {
    @NSApplicationDelegateAdaptor(SpotlightResultOpener.self) private var spotlightResultOpener
    @State private var sharedAIManager: AIServiceManager
    @State private var sharedDataStore: DataStore
    @State private var sharedGenerationService: ChatGenerationService
    @State private var sharedScheduleService: ScheduleService
    // Built in init() alongside the other long-lived services so it can be
    // handed to AppServices for the automation entry points.
    @State private var sharedProfileStore: ProfileStore
    @State private var sharedMCPService: MCPService?
    @State private var servicesProvider = ServicesProvider()
    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode: Bool = true
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystemAppearance: Bool = false
    private var appearance: AppAppearance {
        AppAppearance(matchSystem: matchSystemAppearance, isDarkMode: isDarkMode)
    }
    @AppStorage("enableGlobalShortcut") private var enableGlobalShortcut: Bool = false
    // Drives the File menu's labels — ⌘W closes a tab or the window depending
    // on the layout, and the menu should say which.
    @AppStorage(AppLayout.storageKey) private var layoutRaw: String = AppLayout.classic.rawValue
    @AppStorage(MessageTextSize.storageKey) private var messageTextSize = MessageTextSize.standard
    private var layout: AppLayout { AppLayout(rawValue: layoutRaw) ?? .classic }

    init() {
        Self.handOffToRunningInstanceIfNeeded()
        // Before anything reads the data or the settings.
        Backup.restoreAtLaunch()
        TerminationSignal.install()
        FrontWindow.receiveOpenedFiles()
        OpenAtLogin.watchForLogin()

        // Register the AppStorage default so a fresh install reads `true` here
        // instead of UserDefaults's bool fallback of `false`.
        UserDefaults.standard.register(defaults: ["isDarkMode": true])

        // Always launch with a window.
        //
        // With state restoration on, quitting while the main window is closed
        // makes the next launch restore "no windows" — and because the File
        // menu's New Window item was replaced by New Conversation, there is no
        // way to get one back. The app sits running (the MenuBarExtra keeps it
        // alive) with no UI. Reproduced repeatedly: `open` would activate it
        // but never produce a window.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        let launchAppearance = AppAppearance(
            matchSystem: UserDefaults.standard.bool(forKey: AppAppearance.matchSystemKey),
            isDarkMode: UserDefaults.standard.bool(forKey: AppAppearance.darkModeKey)
        )
        NSApplication.shared.appearance = Self.nsAppearance(for: launchAppearance)

        // Chats have tabs of the app's own. AppKit's put a second Show Tab
        // Bar and Show All Tabs in the View menu.
        NSWindow.allowsAutomaticWindowTabbing = false

        // The generation service outlives any single view so answers keep
        // streaming when the user switches conversations — it needs the same
        // store/manager instances the views get.
        let aiManager = AIServiceManager()
        let dataStore = DataStore()
        let profileStore = ProfileStore()
        let generationService = ChatGenerationService(dataStore: dataStore, aiManager: aiManager)
        _sharedAIManager = State(initialValue: aiManager)
        _sharedDataStore = State(initialValue: dataStore)
        _sharedProfileStore = State(initialValue: profileStore)
        _sharedGenerationService = State(initialValue: generationService)
        _sharedScheduleService = State(initialValue: ScheduleService(dataStore: dataStore, generationService: generationService))

        AutoBackup.shared.start()

        // App Intents are built by the system, outside any SwiftUI
        // environment, so they read these back instead of being injected.
        AppServices.register(
            dataStore: dataStore,
            aiManager: aiManager,
            generationService: generationService,
            profileStore: profileStore
        )
    }

    /// Handles localmind:// URLs — the app's automation surface (Shortcuts,
    /// scripts, other apps). Supported:
    ///   localmind://new                          — start a blank conversation
    ///   localmind://ask?prompt=…&agent=Coder     — ask, optionally via an agent,
    ///                                              a custom tool or in a project
    ///   localmind://open?id=…                    — show a chat (Copy Link)
    private func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            // With nobody signed in, they wait for whoever does.
            FrontWindow.open(url)
            return
        }
        guard url.scheme?.lowercased() == "localmind" else { return }

        // The OAuth redirect has to be handled before the sign-in check: it's
        // a browser returning from an MCP server's consent screen, not a user
        // asking a question.
        if MCPOAuthService.shared.handleCallback(url) { return }

        if url.host?.lowercased() == "new", FrontWindow.isLinkDone() { return }

        guard sharedProfileStore.isSignedIn else { return }

        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            queryItems.first { $0.name == name }?.value
        }

        NSApp.activate(ignoringOtherApps: true)

        switch url.host?.lowercased() ?? "ask" {
        case "new":
            FrontWindow.requestNewChat()

        case "note":
            if let id = Note.id(from: url.absoluteString) { NotificationCenter.default.post(name: .openNote, object: id) }

        case "open":
            // Another profile's chat stays closed, as it is in the sidebar.
            guard let id = ConversationLink.conversationID(from: url),
                  sharedDataStore.belongsToActiveProfile(id) else { return }
            // With no window open, the next one to open shows it.
            if FrontWindow.token == nil { FrontWindow.pendingConversationID = id }
            NotificationCenter.default.post(name: .openConversation, object: id)

        case "ask":
            let prompt = (value("prompt") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else {
                FrontWindow.requestNewChat()
                return
            }
            // With the id of one of the profile's chats (Copy Link gives
            // it), the question goes to that chat.
            if let raw = value("id"), let id = UUID(uuidString: raw),
               askInExistingChat(id, prompt: prompt) {
                return
            }
            startQuickAsk(sharedDataStore.newChat(
                asking: prompt, agent: value("agent"), tool: value("tool"), project: value("project")
            ))

        default:
            break
        }
    }

    /// If LocalMind is already running, activate that copy and exit.
    ///
    /// macOS only prevents a second launch of the *same* bundle on disk, so two
    /// copies at different paths — the usual state on a development machine,
    /// where every Debug and Release build is its own bundle — run happily side
    /// by side. Each one adds its own menu-bar icon and its own set of spawned
    /// MCP servers, and they write to the same Application Support directory,
    /// so the two instances quietly fight over the user's chat history.
    ///
    /// Bringing the existing copy forward is also what a user expects when they
    /// launch an app that's already open.
    private static func handOffToRunningInstanceIfNeeded() {
        // XCTest hosts this app to run the suite. Terminating here would kill
        // the test run whenever a real instance happened to be open.
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard let identifier = Bundle.main.bundleIdentifier else { return }

        let mine = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: identifier)
            .first { $0.processIdentifier != mine && !$0.isTerminated }

        guard let existing else { return }
        existing.activate(options: [.activateAllWindows])
        // exit() rather than NSApp.terminate: this runs before the app is far
        // enough along for the normal termination path to be meaningful.
        exit(0)
    }

    /// Asks in a chat already there and shows it. False when it isn't the
    /// signed-in profile's or is still answering, for a new chat instead.
    private func askInExistingChat(_ id: UUID, prompt: String) -> Bool {
        guard sharedDataStore.belongsToActiveProfile(id),
              !sharedGenerationService.isStreaming(id),
              var conversation = sharedDataStore.conversations.first(where: { $0.id == id }) else { return false }
        conversation.messages.append(ChatMessage(role: .user, content: prompt))
        conversation.updatedAt = Date()
        sharedDataStore.saveConversation(conversation)
        if FrontWindow.token == nil { FrontWindow.pendingConversationID = id }
        NotificationCenter.default.post(name: .openConversation, object: id)
        sharedGenerationService.start(conversationID: id)
        return true
    }

    /// Shared entry point for external asks (URL scheme, Services menu):
    /// saves the conversation, opens it, and starts generating.
    private func startQuickAsk(_ conversation: Conversation, opensWindow: Bool = false) {
        sharedDataStore.saveConversation(conversation)
        if opensWindow {
            FrontWindow.show(conversation.id)
        } else {
            // A link opens a window by itself when there is none.
            if FrontWindow.token == nil { FrontWindow.pendingConversationID = conversation.id }
            NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        }
        sharedGenerationService.start(conversationID: conversation.id)
    }
    
    var body: some Scene {
        WindowGroup("LocalMind", id: "main") {
            Group {
                if sharedProfileStore.isSignedIn {
                    ContentView(
                        aiManager: sharedAIManager,
                        dataStore: sharedDataStore,
                        profileStore: sharedProfileStore,
                        generationService: sharedGenerationService
                    )
                    .modifier(DocumentsCommandReceiver(dataStore: sharedDataStore, aiManager: sharedAIManager))
                    .modifier(StudyCommandReceiver(dataStore: sharedDataStore, aiManager: sharedAIManager))
                    .modifier(SlidesCommandReceiver(dataStore: sharedDataStore, aiManager: sharedAIManager))
                    .modifier(ReportCommandReceiver(dataStore: sharedDataStore))
                    .modifier(PracticeReceiver())
                    .modifier(BookmarksCommandReceiver(dataStore: sharedDataStore))
                    .modifier(ToDosReceiver())
                    .modifier(FeaturesReceiver())
                    .modifier(NotesReceiver(dataStore: sharedDataStore))
                    .modifier(RecordingBarHost())
                    .modifier(CommandPaletteHost(dataStore: sharedDataStore, generationService: sharedGenerationService))
                    .environment(sharedProfileStore)
                } else {
                    SignInView(profileStore: sharedProfileStore, dataStore: sharedDataStore)
                }
            }
                .frame(minWidth: AppTheme.Dimensions.minWindowWidth, minHeight: AppTheme.Dimensions.minWindowHeight)
                .background(AppTheme.Colors.backgroundPrimary)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
                .environment(\.messageTextSize, MessageTextSize.clamped(messageTextSize))
                // A link goes to the window that's open, not to a new one
                // beside it.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onAppear {
                    applyAppearance(appearance)
                    // UI-test hook: land signed in as a guest so smoke tests
                    // skip the sign-in screen on fresh machines.
                    if CommandLine.arguments.contains("--uitest-autosignin"),
                       !sharedProfileStore.isSignedIn {
                        _ = sharedProfileStore.createProfile(displayName: "UI Test", email: "", method: .guest)
                    }

                    // Everything below is app-wide and runs once. ⇧⌘N opens
                    // another main window, and each one's onAppear used to
                    // start a second MCP service — a duplicate process for
                    // every configured server — and re-run the memory sync.
                    guard !AppLaunch.didRunSetup else { return }
                    AppLaunch.didRunSetup = true

                    // Sparkle schedules automatic update checks only once its
                    // controller exists, and the shared updater is created
                    // lazily — so until someone chose Check for Updates…, the
                    // app never checked on its own. Not under test, where an
                    // update prompt would block the run.
                    if NSClassFromString("XCTestCase") == nil,
                       !CommandLine.arguments.contains("--uitest-autosignin") {
                        _ = UpdaterService.shared
                    }

                    // The Dock badge and "answer ready" notification for
                    // answers that land while LocalMind is in the background.
                    sharedGenerationService.onAnswerFinished = { conversation, answer in
                        AnswerNotifier.shared.answerFinished(in: conversation, answer: answer)
                    }

                    // Critically low memory with nothing being answered: an
                    // idle model can hold gigabytes for the rest of its
                    // keep-alive, so Ollama is asked to free it now.
                    MemoryPressureMonitor.shared.onCriticalPressure = { [sharedAIManager, sharedGenerationService] in
                        guard sharedAIManager.currentBackend == .ollama,
                              sharedGenerationService.activeGenerationCount == 0 else { return false }
                        Task { await sharedAIManager.unloadOllamaModels() }
                        return true
                    }

                    // "Ask LocalMind" in every app's Services menu.
                    servicesProvider.onAsk = { text in
                        guard sharedProfileStore.isSignedIn else { return }
                        NSApp.activate(ignoringOtherApps: true)
                        startQuickAsk(sharedDataStore.newChat(asking: text), opensWindow: true)
                    }
                    servicesProvider.onSaveNote = { text in
                        guard sharedProfileStore.isSignedIn else { return }
                        let note = Note(page: WritingPage(text: text))
                        sharedDataStore.saveNote(note)
                        NSApp.activate(ignoringOtherApps: true)
                        NotificationCenter.default.post(name: .openNote, object: note.id)
                    }
                    servicesProvider.onReply = { text in
                        guard sharedProfileStore.isSignedIn else { return }
                        LetterDesk.shared.reply(to: text)
                        NSApp.activate(ignoringOtherApps: true)
                        AppWindows.open(LetterView.windowID)
                    }
                    servicesProvider.onProofread = { [sharedAIManager] text in
                        guard sharedProfileStore.isSignedIn else { return }
                        ProofreadDesk.shared.begin(with: text)
                        NSApp.activate(ignoringOtherApps: true)
                        AppWindows.open(ProofreadView.windowID)
                        Task {
                            await AppServices.waitUntilReady(needsBackend: true)
                            ProofreadDesk.shared.check(with: sharedAIManager)
                        }
                    }
                    servicesProvider.onSummarize = { text in
                        guard sharedProfileStore.isSignedIn else { return }
                        NSApp.activate(ignoringOtherApps: true)
                        let request = ServicesProvider.summaryRequest(for: text)
                        startQuickAsk(sharedDataStore.newChat(asking: request.prompt, title: request.title), opensWindow: true)
                    }
                    servicesProvider.onSummarizeFiles = { files in
                        guard sharedProfileStore.isSignedIn else { return }
                        for file in files {
                            FrontWindow.open(file, asking: files.count == 1 ? "Summarize this." : "Summarize these.")
                        }
                    }
                    servicesProvider.onRewrite = { text, rewrite in
                        // The menu may have just started LocalMind.
                        await AppServices.waitUntilReady(needsBackend: true)
                        guard sharedProfileStore.isSignedIn else { throw TextRewriteError.notSignedIn }
                        return try await sharedAIManager.rewrite(text, as: rewrite)
                    }
                    NSApp.servicesProvider = servicesProvider
                    NSUpdateDynamicServices()
                    let mcpService = MCPService(dataStore: sharedDataStore)
                    sharedMCPService = mcpService
                    sharedAIManager.setMCPService(mcpService)

                    // Stop the servers we spawned before the process goes away.
                    // Child processes are reparented rather than killed when
                    // their parent exits, so skipping this leaves one server
                    // process per configured server running after every quit.
                    NotificationCenter.default.addObserver(
                        forName: NSApplication.willTerminateNotification,
                        object: nil,
                        queue: .main
                    ) { [sharedGenerationService] _ in
                        // Synchronous on purpose. This runs on the main thread
                        // moments before the process exits, so an async hop
                        // would simply never get scheduled — and waiting on a
                        // @MainActor task from here deadlocks the very thread
                        // that would run it. The registry terminates the child
                        // processes directly, with no suspension.
                        MCPProcessRegistry.shared.terminateAll()
                        // An answer still being written is kept as far as it
                        // got, marked stopped, as the Stop button keeps it.
                        // It used to be lost, the question left unanswered.
                        MainActor.assumeIsolated {
                            sharedGenerationService.stopAll()
                            KnowledgeBaseStore.saveWhatWaits()
                        }
                        // Chat memory, the knowledge base and conversations
                        // save in the background; let the last saves land.
                        ChatMemoryStore.waitForPendingSaves()
                        KnowledgeBaseStore.waitForPendingSaves()
                        DataStore.waitForPendingSaves()
                        // A focus session still running is saved as stopped
                        // rather than lost, and its alert is taken back.
                        MainActor.assumeIsolated {
                            FocusTimerModel.shared.finish(completed: false)
                        }
                    }
                    UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
                    BubbleWindowController.shared.setup(aiManager: sharedAIManager, dataStore: sharedDataStore, generationService: sharedGenerationService, profileStore: sharedProfileStore)

                    // Hand the data store a one-time migration hook so the
                    // first profile adopts pre-existing (pre-profiles) chats.
                    let dataStoreRef = sharedDataStore
                    sharedProfileStore.onFirstProfileCreated = { firstProfileID in
                        dataStoreRef.claimOrphanConversations(forProfile: firstProfileID)
                    }

                    // Catch up the cross-conversation memory index with chats
                    // that changed while the feature was off or the app closed.
                    if ChatMemoryStore.isEnabled {
                        let conversations = sharedDataStore.conversations
                        Task { await ChatMemoryStore.shared.syncAll(conversations) }
                    }

                    if NSClassFromString("XCTestCase") == nil {
                        SpotlightChats.shared.follow(sharedDataStore, sharedProfileStore)
                    }

                    // The knowledge base catches up with its watched folders
                    // too. Not under test: that would be the real library.
                    if NSClassFromString("XCTestCase") == nil {
                        Task { await KnowledgeBaseStore.catchUpAtLaunch() }
                    }

                    HotkeyManager.shared.onHotkeyPressed = {
                        BubbleWindowController.shared.toggle()
                    }
                    if enableGlobalShortcut {
                        HotkeyManager.shared.registerHotkey()
                    }
                }
                .onChange(of: appearance) { _, newValue in
                    applyAppearance(newValue)
                }
                .onChange(of: enableGlobalShortcut) { _, isEnabled in
                    if isEnabled {
                        HotkeyManager.shared.registerHotkey()
                    } else {
                        HotkeyManager.shared.unregisterHotkey()
                    }
                }
        }
        // The chat's header and the sidebar are the title bar.
        .windowStyle(.hiddenTitleBar)
        .commands {
            // AppKit's own Toggle Sidebar works on a split view, which this
            // layout isn't, so the item did nothing.
            CommandGroup(replacing: .sidebar) {
                Button("Toggle Sidebar") {
                    NotificationCenter.default.post(name: .toggleAppSidebar, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
            }
            // Replace the default "New Window" (⌘N) with "New Conversation",
            // matching ChatGPT/Claude desktop and what the in-app help claims.
            // The window can't call into ContentView's @State directly, so we
            // bridge through a notification ContentView listens for.
            CommandGroup(replacing: .newItem) {
                Button(layout == .tabbed ? "New Tab" : "New Conversation") {
                    FrontWindow.startNewChat()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New Temporary Chat") {
                    FrontWindow.nextChatIsTemporary = true
                    FrontWindow.startNewChat()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])

                NewWindowButton()

                Section {
                    Button("Go to Anything…") {
                        FrontWindow.send(.showPalette)
                    }
                    .keyboardShortcut("k", modifiers: .command)

                    Button("Open Conversation…") {
                        FrontWindow.send(.showTabPicker)
                    }
                    .keyboardShortcut("t", modifiers: .command)

                    Button("Search Chats…") {
                        FrontWindow.send(.searchChats)
                    }
                    .keyboardShortcut("f", modifiers: [.command, .option])

                    Button("Your Documents…") {
                        FrontWindow.send(.showDocuments)
                    }
                    .keyboardShortcut("d", modifiers: [.command, .shift])

                    Button("Bookmarks…") {
                        FrontWindow.send(.showBookmarks)
                    }
                    .keyboardShortcut("b", modifiers: [.command, .shift])

                    Button("Study…") {
                        FrontWindow.send(.showStudy)
                    }
                    .keyboardShortcut("y", modifiers: [.command, .shift])

                    Button("Slides…") {
                        FrontWindow.send(.showSlides)
                    }
                    .keyboardShortcut("p", modifiers: [.command, .option])

                    Button("Write a Report…") {
                        FrontWindow.send(.writeReport)
                    }
                    .keyboardShortcut("e", modifiers: [.command, .option])

                    Button("Practice a Conversation…") {
                        FrontWindow.send(.practice)
                    }

                    LetterButton()

                    TranslateButton()

                    ProofreadButton()

                    PodcastsButton()

                    ReaderButton()

                    MindMapsButton()

                    PlansButton()

                    MiniAppsButton()

                    TodayButton()

                    TablesButton()

                    NotesButton()

                    CompareDocumentsButton()
                }

                if MeetingRecorder.isOffered {
                    Button("Record a Meeting or Voice Note") {
                        FrontWindow.send(.recordMeeting)
                    }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                }

                Section {
                    // Through the tabs, or without tabs the chats in the sidebar.
                    Button(layout == .tabbed ? "Show Next Tab" : "Show Next Chat") {
                        NotificationCenter.default.post(name: .selectAdjacentTab, object: 1)
                    }
                    .keyboardShortcut(.tab, modifiers: .control)

                    Button(layout == .tabbed ? "Show Previous Tab" : "Show Previous Chat") {
                        NotificationCenter.default.post(name: .selectAdjacentTab, object: -1)
                    }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])

                    if layout == .tabbed {
                        Menu("Show Tab") {
                            ForEach(1...9, id: \.self) { number in
                                Button(number == 9 ? "Last Tab" : "Tab \(number)") {
                                    NotificationCenter.default.post(name: .selectTabNumber, object: number)
                                }
                                .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                            }
                        }
                    }
                }
            }

            // In place of AppKit's own Close.
            CommandGroup(replacing: .saveItem) {
                if layout == .tabbed {
                    Button("Reopen Closed Tab") {
                        NotificationCenter.default.post(name: .reopenClosedTab, object: nil)
                    }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                }

                // Safari's tab shortcuts. In the sidebar layout ⌘W has to keep
                // meaning "close the window", so it hands the action back when
                // there are no tabs to close.
                Button(layout == .tabbed ? "Close Tab" : "Close Window") {
                    // With Settings or the Focus Timer in front, ⌘W closes
                    // that window; it closed a chat tab behind it.
                    if AppLayout.current == .tabbed, FrontWindow.keyToken != nil {
                        NotificationCenter.default.post(name: .closeCurrentTab, object: nil)
                    } else {
                        NSApp.keyWindow?.performClose(nil)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)

                if layout == .tabbed {
                    Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                        .keyboardShortcut("w", modifiers: [.command, .shift])
                }
                Button("Close All Windows") {
                    for window in NSApp.windows where window.isVisible && window.styleMask.contains(.closable) {
                        window.performClose(nil)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
            }
            FocusTimerCommand()

            // AppKit's own Print… sent print: to whatever had focus, which
            // printed the message field. This prints the conversation, on the
            // same pages as the PDF export.
            CommandGroup(replacing: .printItem) {
                // The paper size and orientation the PDF export and printing use.
                Button("Page Setup…") {
                    NSPageLayout().runModal()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("Print…") {
                    NotificationCenter.default.post(name: .printConversation, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)
            }
            // After the print items above: its Export As goes before them, and
            // replacing a group drops what was put there earlier. It was never
            // in the menu.
            ChatCommands(dataStore: sharedDataStore, generationService: sharedGenerationService)

            // The size of the text in conversations. macOS has no setting that
            // scales an app's own fonts, so this is the way to read larger.
            CommandGroup(after: .toolbar) {
                Button("Bigger Text") {
                    messageTextSize = MessageTextSize.bigger(than: messageTextSize)
                }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(messageTextSize >= MessageTextSize.largest)

                Button("Smaller Text") {
                    messageTextSize = MessageTextSize.smaller(than: messageTextSize)
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(messageTextSize <= MessageTextSize.smallest)

                Button("Actual Size") {
                    messageTextSize = MessageTextSize.standard
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(messageTextSize == MessageTextSize.standard)

                Divider()
            }

            CommandGroup(before: .help) {
                Button("What LocalMind Can Do") {
                    FrontWindow.send(.showFeatures)
                }
            }

            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    UpdaterService.shared.checkForUpdates()
                }
            }
        }
        
        Window("Compare Documents", id: CompareDocumentsView.windowID) {
            CompareDocumentsView(dataStore: sharedDataStore, generationService: sharedGenerationService)
                .frame(minWidth: 640, minHeight: 420)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 880, height: 640)
        .commandsRemoved()

        Window("Translate", id: TranslateView.windowID) {
            TranslateView(aiManager: sharedAIManager)
                .frame(minWidth: 680, minHeight: 360)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 920, height: 560)
        .commandsRemoved()

        Window("Today", id: TodayView.windowID) {
            TodayView(dataStore: sharedDataStore, aiManager: sharedAIManager, generationService: sharedGenerationService)
                .frame(minWidth: 580, minHeight: 440)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 760, height: 660)
        .commandsRemoved()

        Window("Plans", id: PlansView.windowID) {
            PlansView(dataStore: sharedDataStore, aiManager: sharedAIManager, generationService: sharedGenerationService)
                .frame(minWidth: 560, minHeight: 440)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 720, height: 620)
        .commandsRemoved()

        Window("Mini Apps", id: MiniAppsView.windowID) {
            MiniAppsView(dataStore: sharedDataStore, aiManager: sharedAIManager)
                .frame(minWidth: 480, minHeight: 440)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 760, height: 620)
        .commandsRemoved()

        WindowGroup("Mini App", id: MiniAppView.windowID, for: UUID.self) { $id in
            MiniAppView(id: id, dataStore: sharedDataStore, aiManager: sharedAIManager)
                .frame(minWidth: 380, minHeight: 360)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 560, height: 720)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Write", id: LetterView.windowID) {
            LetterView(aiManager: sharedAIManager)
                .frame(minWidth: 820, minHeight: 440)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 960, height: 600)
        .commandsRemoved()

        Window("Proofread", id: ProofreadView.windowID) {
            ProofreadView(aiManager: sharedAIManager)
                .frame(minWidth: 720, minHeight: 380)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 960, height: 600)
        .commandsRemoved()

        // Its own window, to listen to while chatting.
        Window("Podcasts", id: PodcastsView.windowID) {
            PodcastsView(dataStore: sharedDataStore, aiManager: sharedAIManager)
                .frame(minWidth: 440, minHeight: 460)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 520, height: 640)
        .commandsRemoved()

        Window("Notes", id: NotesView.windowID) {
            NotesView(dataStore: sharedDataStore, aiManager: sharedAIManager)
                .modifier(ToDosReceiver())
                .frame(minWidth: 640, minHeight: 400)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 880, height: 620)
        .commandsRemoved()

        Window("Reader", id: ReaderView.windowID) {
            ReaderView(dataStore: sharedDataStore, aiManager: sharedAIManager)
                .frame(minWidth: 680, minHeight: 460)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 1000, height: 760)
        .commandsRemoved()

        Window("Tables", id: TablesView.windowID) {
            TablesView(aiManager: sharedAIManager)
                .frame(minWidth: 640, minHeight: 600)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 920, height: 760)
        .commandsRemoved()

        Window("Mind Maps", id: MindMapsView.windowID) {
            MindMapsView(dataStore: sharedDataStore, aiManager: sharedAIManager, generationService: sharedGenerationService)
                .frame(minWidth: 620, minHeight: 420)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 960, height: 640)
        .commandsRemoved()

        // Its own window, so a session can run beside the chats. The session
        // lives in FocusTimerModel, so closing the window doesn't stop it.
        Window("Focus Timer", id: "focus-timer") {
            FocusTimerView(aiManager: sharedAIManager, dataStore: sharedDataStore)
                .frame(minWidth: 420, minHeight: 560)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        .defaultSize(width: 460, height: 640)
        // The Window menu listed it twice: once by itself, and once from
        // NewWindowButton, which has the shortcut.
        .commandsRemoved()

        Settings {
            SettingsView(
                aiManager: sharedAIManager,
                dataStore: sharedDataStore,
                mcpService: sharedMCPService,
                profileStore: sharedProfileStore,
                scheduleService: sharedScheduleService
            )
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
        }
        
        // Use the label initializer so we can attach a tooltip (.help) to the icon
        MenuBarExtra {
            QuickActionPanel(aiManager: sharedAIManager, dataStore: sharedDataStore, generationService: sharedGenerationService, profileStore: sharedProfileStore)
                .preferredColorScheme(appearance.colorScheme)
                .tint(AppTheme.Colors.controlTint)
                .environment(\.messageTextSize, MessageTextSize.clamped(messageTextSize))
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.window)
    }

    /// nil means "inherit", which for the app means following macOS.
    static func nsAppearance(for choice: AppAppearance) -> NSAppearance? {
        switch choice {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// Sync `NSApp.appearance` with the user's preference so the dynamic
    /// NSColors in Theme.swift (which gate on `NSColor.darkAqua`) match
    /// SwiftUI's environment. Without this, MenuBarExtra and floating
    /// panels render in the system appearance instead of the app's.
    ///
    /// Under "Match System" everything is set back to nil so it follows macOS,
    /// including when the system appearance changes later.
    private func applyAppearance(_ choice: AppAppearance) {
        let appearance = Self.nsAppearance(for: choice)
        NSApp.appearance = appearance
        // MenuBarExtra and floating panels cache appearance on first show;
        // explicitly push it to every existing window so they re-render.
        for window in NSApp.windows {
            window.appearance = appearance
        }
    }
}
