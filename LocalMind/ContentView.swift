//
//  ContentView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The main window that menu commands and hand-offs (⌘N, ⌘W, opening a chat
/// from the bubble or a shortcut) go to: the one in front, or the one most
/// recently in front while another kind of window — Settings, the Focus
/// Timer — has focus.
@MainActor
enum FrontWindow {
    static var token: UUID?
    /// The chat window that's key right now; nil while another window —
    /// Settings, the Focus Timer — is in front.
    static var keyToken: UUID?
    /// A chat to show in the next window that opens: "Open in New Window".
    static var pendingConversationID: UUID?

    /// Shows a chat in the front chat window, or in a new one when none is
    /// open: the app carries on in the menu bar after its last window closes,
    /// and there "Open in main window" and a click on an "answer ready"
    /// notification had nothing to show the chat in.
    static func show(_ id: UUID) {
        guard token == nil else {
            NotificationCenter.default.post(name: .openConversation, object: id)
            return
        }
        pendingConversationID = id
        // Still launching: its window is on the way and will show the chat.
        guard !NSApp.windows.contains(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) else { return }
        // Only a view can open a SwiftUI window, and these callers aren't
        // in one. One of the app's own links opens it.
        NSWorkspace.shared.open(
            [ConversationLink.url(for: id)],
            withApplicationAt: Bundle.main.bundleURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    /// A new chat was asked for with no window open; the next one to open
    /// starts it.
    static var wantsNewChat = false

    /// The next new chat is a temporary one.
    static var nextChatIsTemporary = false

    /// Files opened with LocalMind, for the new chat they're to go in.
    private static var openedFiles: [URL] = []
    /// What to ask about them, at once: "Summarize this."
    private static var openedFilesQuestion: String?
    private static var arriving: Task<Void, Never>?

    /// A file opened with LocalMind, from the Finder's Open With or dropped
    /// on the Dock icon. Several come one at a time; together they go in one
    /// new chat.
    static func open(_ file: URL, asking question: String? = nil) {
        openedFiles.append(file)
        openedFilesQuestion = question ?? openedFilesQuestion
        arriving?.cancel()
        arriving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            // Opened with a file, the app comes up without a window of its
            // own accord. Given a moment in case one is on its way.
            for _ in 0..<12 where token == nil && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            arriving = nil
            NSApp.activate(ignoringOtherApps: true)
            startNewChat()
        }
    }

    private static var launchObserver: (any NSObjectProtocol)?

    /// Takes over what the Finder sends for files. Left to SwiftUI, they
    /// opened a second window beside the one there, and none at all when
    /// they were what started the app.
    static func receiveOpenedFiles() {
        // Once AppKit has set up its own handling, before the first arrives.
        launchObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willFinishLaunchingNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                NSAppleEventManager.shared().setEventHandler(
                    OpenedFiles.shared, andSelector: #selector(OpenedFiles.open(_:reply:)),
                    forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments)
                )
            }
        }
    }

    private final class OpenedFiles: NSObject {
        static let shared = OpenedFiles()

        @objc func open(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
            guard let list = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)), list.numberOfItems > 0 else { return }
            for index in 1...list.numberOfItems {
                if let data = list.atIndex(index)?.coerce(toDescriptorType: DescType(typeFileURL))?.data,
                   let file = URL(dataRepresentation: data, relativeTo: nil) {
                    FrontWindow.open(file)
                }
            }
        }
    }

    /// The files waiting for a new chat, handed to the one that asks first.
    static func takeOpenedFiles() -> (files: [URL], question: String?) {
        guard arriving == nil else { return ([], nil) }
        defer {
            openedFiles = []
            openedFilesQuestion = nil
        }
        return (openedFiles, openedFilesQuestion)
    }

    /// Starts a new chat in the front chat window, or in the next one to
    /// open. With none open nobody was listening, and the window that opened
    /// showed the last chat instead of a new one.
    static func requestNewChat() {
        wantsNewChat = token == nil
        NotificationCenter.default.post(name: .newConversation, object: nil)
    }

    /// File → New Chat. With every window closed it did nothing: it takes
    /// the place of New Window, so there was no way to open one with ⌘N.
    static func startNewChat() {
        requestNewChat()
        if token == nil { showAny() }
    }

    /// Brings the app's window forward, or opens one, for the sign-in it shows
    /// while nobody is signed in.
    static func showAny() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let link = URL(string: "localmind://new") {
            isOwnLinkComing = true
            NSWorkspace.shared.open([link], withApplicationAt: Bundle.main.bundleURL,
                                    configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The link that opens a window is on its way back to the app.
    private static var isOwnLinkComing = false

    /// Whether a "new chat" link is the app's own and its window has started
    /// the chat already. On a slow Mac the link came late and started a second
    /// one, and the file the first was opened for was nowhere to be seen.
    static func isLinkDone() -> Bool {
        defer { isOwnLinkComing = false }
        return isOwnLinkComing && !wantsNewChat && !windows.isEmpty
    }

    /// Each chat window, by its token, to bring forward.
    private static var windows: [UUID: WeakWindow] = [:]

    private final class WeakWindow {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    static func register(_ window: NSWindow, for token: UUID) {
        guard windows[token]?.window !== window else { return }
        windows = windows.filter { $0.value.window != nil }
        windows[token] = WeakWindow(window)
    }

    /// For the menu's commands that show something over a chat window. Only a
    /// window in front listens, so from Notes or Settings ⌘K and the rest did
    /// nothing at all.
    static func send(_ name: Notification.Name) {
        let isWaiting: Bool
        if keyToken != nil || token.flatMap({ windows[$0]?.window?.attachedSheet }) != nil {
            isWaiting = false
        } else {
            isWaiting = true
            if let token { bringForward(token) } else { showAny() }
        }
        // Once it's in front.
        DispatchQueue.main.asyncAfter(deadline: .now() + (isWaiting ? 0.35 : 0)) {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }

    /// Puts the token's window in front: a chat started or opened from the
    /// menu with Settings in front used to appear behind it.
    static func bringForward(_ token: UUID) {
        guard let window = windows[token]?.window, !window.isKeyWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

struct ContentView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let profileStore: ProfileStore
    let generationService: ChatGenerationService

    @State private var selectedSelection: SidebarSelection = .chat
    /// Bumped by ⌥⌘F; the sidebar opens its search field.
    @State private var sidebarSearchRequest = 0
    /// ⌃Tab or ⇧⌃Tab without tabs: the sidebar selects the chat after or before.
    @State private var adjacentChatRequest: AdjacentChatRequest?
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.undoManager) private var undoManager
    /// The chat Chat → Delete… is asking about.
    @State private var conversationPendingDeletion: Conversation?
    /// Identifies this window to `FrontWindow`.
    @State private var windowToken = UUID()
    @State private var selectedConversationID: UUID?
    /// Unsent conversations, keyed by id — they have nothing on disk yet, so
    /// the tab strip and the chat binding both resolve them from here.
    ///
    /// This is a dictionary, not a single optional, because the tab layout can
    /// have several unsent drafts open at once. With one slot, opening a second
    /// new tab replaced the first: its id stayed in `openTabIDs` but resolved to
    /// nothing, so that tab vanished from the strip while remaining stuck in the
    /// list — unselectable and uncloseable.
    @State private var draftConversations: [UUID: Conversation] = [:]
    /// When this window opened to show a new chat, if it did: the link that
    /// opened it asks for one as well, right after.
    @State private var openedForNewChat: Date?

    // First-run onboarding: shown once, then never again.
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showingOnboarding = false

    // Which shell we're wearing. Stored as a String because @AppStorage can't
    // hold a bare enum; `layout` is the typed view onto it.
    @AppStorage(AppLayout.storageKey) private var layoutRaw: String = AppLayout.classic.rawValue
    private var layout: AppLayout { AppLayout(rawValue: layoutRaw) ?? .classic }

    // MARK: Tab-layout state

    /// Conversations the user has open, in strip order. Only meaningful in the
    /// tabbed layout — `selectedConversationID` stays the single source of
    /// truth for what's on screen in both layouts, and this list follows it.
    @State private var openTabIDs: [UUID] = []
    /// Tabs closed this session, oldest first. ⇧⌘T pops from the end.
    @State private var recentlyClosedIDs: [UUID] = []
    /// In the tabbed layout the sidebar is a drawer, hidden until asked for.
    @AppStorage("tabbedSidebarVisible") private var isTabbedSidebarVisible = false
    /// ⌘T / ＋ / "Search All…" all raise the same picker.
    @State private var showingTabPicker = false

    /// Open tabs survive relaunch, the way Safari reopens your windows.
    private static let persistedTabsKey = "openTabIDs"
    private static let persistedActiveTabKey = "activeTabID"

    // MARK: Sidebar sizing

    // Persisted width is only read on launch and written on drag end
    @AppStorage("sidebarWidth") private var persistedSidebarWidth: Double = 260
    @State private var liveSidebarWidth: Double = 260
    @State private var dragStartWidth: Double? = nil

    /// Upper bound for the draggable sidebar width. Kept modest so dragging
    /// can't swallow the window — the chat column always keeps the majority of
    /// the space. (The compact minimum is 70.)
    private let maxSidebarWidth: Double = 320

    /// Narrowest the tabbed layout's sidebar drawer may get. Unlike the classic
    /// sidebar it never collapses to an icon rail, so it can't go below the
    /// width its full-size content needs.
    private let tabbedSidebarMinWidth: Double = 200

    /// Total width of the drag handle (line + its padding), which stays 12pt in
    /// both its resting and hovered states. The drawer animation needs it as a
    /// constant so the slide doesn't jitter when the handle highlights.
    private let resizerWidth: CGFloat = 12

    private var tabbedSidebarTargetWidth: CGFloat {
        CGFloat(max(liveSidebarWidth, tabbedSidebarMinWidth))
    }

    // Resizer UX state
    @State private var isHoveringResizer = false
    @GestureState private var isDraggingResizer = false
    @State private var hoverTask: Task<Void, Never>?

    private var isSidebarCompact: Binding<Bool> {
        Binding(
            get: { liveSidebarWidth < 140 },
            set: { compact in
                withAnimation(AppTheme.Animations.spring) {
                    liveSidebarWidth = compact ? 70 : 260
                }
                persistedSidebarWidth = liveSidebarWidth
            }
        )
    }

    /// In the tabbed layout the sidebar has no compact (icon-rail) form — it's
    /// either open as a drawer or gone. The tab strip's button is the only
    /// control for that, so the sidebar header hides its own copy and this
    /// binding just reports "never compact".
    ///
    /// The setter is kept as a safety net: anything inside SidebarView that
    /// still writes to `isCompact` closes the drawer rather than silently
    /// squeezing the sidebar to a 70pt rail it has no layout for.
    private var tabbedSidebarCompact: Binding<Bool> {
        Binding(
            get: { false },
            set: { _ in
                withAnimation(AppTheme.Animations.drawer) {
                    isTabbedSidebarVisible = false
                }
            }
        )
    }

    private func registerWindow(_ window: NSWindow) {
        FrontWindow.register(window, for: windowToken)
        MainWindowFrame.adopt(window)
    }

    private var isCommandTarget: Bool {
        FrontWindow.token == nil || FrontWindow.token == windowToken
    }

    /// The window's layout. Its own property: one more modifier in `body`
    /// was more than the type checker would take.
    private var currentLayout: some View {
        Group {
            switch layout {
            case .classic: classicLayout
            case .tabbed:  tabbedLayout
            }
        }
        // For the Chat menu, which acts on the front window's chat.
        .focusedSceneValue(\.selectedConversationID, selectedConversationID)
        // Another window closed: its tabs aren't kept for the next launch.
        .onChange(of: dataStore.openChatIDs.count) { _, _ in persistOpenTabs() }
        .onReceive(NotificationCenter.default.publisher(for: .beginChat)) { note in
            guard isCommandTarget, let chat = note.object as? Conversation else { return }
            DispatchQueue.main.async {
                selectedSelection = SidebarSelection(for: chat)
                begin(chat)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .deleteConversation)) { note in
            guard isCommandTarget, let id = note.object as? UUID,
                  let conversation = dataStore.conversations.first(where: { $0.id == id }) else { return }
            DispatchQueue.main.async { conversationPendingDeletion = conversation }
        }
        .confirmationDialog(
            "Delete \u{201C}\(conversationPendingDeletion?.title ?? "this chat")\u{201D}?",
            isPresented: Binding(
                get: { conversationPendingDeletion != nil },
                set: { if !$0 { conversationPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: conversationPendingDeletion
        ) { conversation in
            Button("Delete", role: .destructive) { deleteFromMenu(conversation) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The chat and everything LocalMind remembers from it are removed. Edit \u{2192} Undo brings it back.")
        }
    }

    /// Chat → Delete…, confirmed. With tabs the strip moves to a neighbour
    /// when the chat goes; without, a new chat takes its place.
    private func deleteFromMenu(_ conversation: Conversation) {
        dataStore.deleteConversation(conversation, undoable: true)
        SidebarView.registerUndo(ofDeleting: conversation.id, in: dataStore, with: undoManager)
        if layout == .classic, selectedConversationID == conversation.id {
            selectedConversationID = nil
        }
    }

    /// The window: layout, lifecycle and sheets. The menu commands are
    /// attached in `body`; as one modifier chain the two were too long for
    /// the type checker (Xcode 27 gave up on it).
    private var shell: some View {
        currentLayout
        // NOTE: do not put .animation(_:value:) on this Group. Animating the
        // whole shell on selectedConversationID puts the tab strip inside an
        // animated ancestor that competes with its own
        // .animation(tab, value: tabs), and SwiftUI defers the strip's
        // invalidation — it renders one interaction behind, so closing a tab
        // appears to do nothing until the next click. The pane crossfade is
        // scoped to detailView instead.
        .background(WindowChrome(onWindow: registerWindow))
        .onAppear {
            // Clamp any previously-persisted width to the current cap, so a
            // value saved before the cap existed can't reopen the sidebar wide.
            liveSidebarWidth = min(persistedSidebarWidth, maxSidebarWidth)
            // Bring back last session's tabs before seeding, so a restored
            // strip isn't clobbered by a fresh draft.
            restoreOpenTabs()
            // Opened with "Open in New Window": this window shows that chat.
            if let pending = FrontWindow.pendingConversationID {
                FrontWindow.pendingConversationID = nil
                FrontWindow.wantsNewChat = false
                // Asked for before someone else signed in: not theirs to see.
                if dataStore.belongsToActiveProfile(pending) {
                    selectedSelection = dataStore.conversations.first { $0.id == pending }
                        .map(SidebarSelection.init(for:)) ?? .chat
                    selectedConversationID = pending
                }
            }
            if FrontWindow.wantsNewChat {
                FrontWindow.wantsNewChat = false
                openedForNewChat = Date()
                startNewConversation()
            } else {
                select(selectedConversationID)
            }
            if !hasCompletedOnboarding {
                if dataStore.conversations.isEmpty {
                    showingOnboarding = true
                } else {
                    // Upgrading users with existing history aren't new — don't
                    // greet them with a first-run wizard.
                    hasCompletedOnboarding = true
                }
            }
        }
        .task {
            // A second window needn't look for the server again: while it did,
            // the first one's chat couldn't send.
            guard aiManager.currentService == nil else { return }
            await aiManager.detectAndConnect()
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(aiManager: aiManager) {
                hasCompletedOnboarding = true
                showingOnboarding = false
            }
            // First-run setup shouldn't be dismissible by accident — the
            // explicit "Start Chatting" / "Skip" buttons are the exits.
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showingTabPicker) {
            TabPickerView(
                conversations: dataStore.conversationsForActiveProfile(),
                openTabIDs: Set(openTabIDs),
                onPick: { id in
                    showingTabPicker = false
                    // The sidebar shows the list the chat is in, as a link does.
                    selectedSelection = dataStore.conversations.first { $0.id == id }
                        .map(SidebarSelection.init(for:)) ?? .chat
                    select(id)
                },
                onNewChat: {
                    showingTabPicker = false
                    startNewConversation()
                },
                onCancel: { showingTabPicker = false }
            )
        }
        .onChange(of: profileStore.currentProfileID) { _, _ in
            // Switching profiles must not leave another profile's conversation
            // (or a half-typed draft) on screen. Clear the selection so the
            // detail pane falls back to a fresh draft for the new profile —
            // and drop the tab strip, which is full of the old profile's chats.
            // Back to Chat too: a selected project may be the old profile's,
            // and the fresh draft would be born into it, with its instructions.
            // The drafts themselves stay: the chat leaving the screen still
            // saves what was typed, under the profile it belongs to.
            selectedSelection = .chat
            selectedConversationID = nil
            openTabIDs = []
            recentlyClosedIDs = []
        }
        .onChange(of: selectedConversationID) { _, _ in
            // Persisting only writes to UserDefaults — no view state is touched,
            // so it's safe to do reactively. Opening the tab is NOT: see `select`.
            persistOpenTabs()
            noteOpenChats()
        }
        .onChange(of: openTabIDs) { _, _ in
            noteOpenChats()
            persistOpenTabs()
        }
        .onChange(of: dataStore.conversations.count) { _, _ in
            pruneDeletedTabs()
            // A new tab's chat is only saved with its first message, and by
            // then its tab had been left out: quitting without switching
            // tabs lost it.
            persistOpenTabs()
        }
        .onChange(of: layoutRaw) { _, _ in
            // Switching into the tabbed layout mid-session: the current chat
            // becomes the first tab, so the strip is never empty.
            select(selectedConversationID)
            // Those deleted in the other layout were still in the strip's
            // list, and ⌃Tab went to an empty chat.
            pruneDeletedTabs()
            noteOpenChats()
        }
        // Menu commands reach us through NotificationCenter, which delivers
        // synchronously on the poster's run-loop turn — mid-menu-dispatch, not
        // during a normal event cycle. Mutating view state there gets deferred:
        // ⌘W would close a tab but the strip wouldn't repaint until the next
        // click. Hopping to the next main-queue tick puts the mutation in a
        // clean turn so it renders immediately.
        //
        // Every main window hears every one of these, so each acts only if
        // it's the window commands are meant for. Otherwise, with two windows
        // open, ⌘W closed a tab in both and ⌘N started a chat in each.
        .onChange(of: controlActiveState, initial: true) { _, state in
            if state == .key || FrontWindow.token == nil {
                FrontWindow.token = windowToken
            }
            if state == .key {
                FrontWindow.keyToken = windowToken
            } else if FrontWindow.keyToken == windowToken {
                FrontWindow.keyToken = nil
            }
        }
        .onDisappear {
            dataStore.openChatIDs[windowToken] = nil
            if FrontWindow.token == windowToken { FrontWindow.token = nil }
            if FrontWindow.keyToken == windowToken { FrontWindow.keyToken = nil }
        }
    }

    var body: some View {
        shell
        .onReceive(NotificationCenter.default.publisher(for: .newConversation)) { _ in
            guard isCommandTarget else { return }
            FrontWindow.wantsNewChat = false
            DispatchQueue.main.async {
                let isSameRequest = openedForNewChat.map { Date().timeIntervalSince($0) < 2 } ?? false
                openedForNewChat = nil
                if !isSameRequest { startNewConversation() }
                FrontWindow.bringForward(windowToken)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openConversation)) { note in
            // The Agent Team panel saves a run as a conversation and asks us
            // to show it so the user can keep talking to that agent.
            // Not another profile's chat — a notification for one of its
            // answers, say.
            guard isCommandTarget, let id = note.object as? UUID,
                  dataStore.belongsToActiveProfile(id) else { return }
            DispatchQueue.main.async {
                // The list the chat is in — a copy of a project chat stays
                // in the project.
                selectedSelection = dataStore.conversations.first { $0.id == id }
                    .map(SidebarSelection.init(for:)) ?? .chat
                select(id)
                FrontWindow.bringForward(windowToken)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .closeCurrentTab)) { _ in
            guard isCommandTarget else { return }
            DispatchQueue.main.async {
                if let id = selectedConversationID { closeTab(id) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reopenClosedTab)) { _ in
            guard isCommandTarget else { return }
            DispatchQueue.main.async { reopenLastClosedTab() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openUnsentChat)) { note in
            guard isCommandTarget, let id = note.object as? UUID else { return }
            DispatchQueue.main.async { openUnsent(id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .searchChats)) { _ in
            guard isCommandTarget else { return }
            DispatchQueue.main.async {
                // A sidebar to search in: the drawer open, the rail widened.
                if layout == .tabbed {
                    withAnimation(AppTheme.Animations.drawer) { isTabbedSidebarVisible = true }
                } else if isSidebarCompact.wrappedValue {
                    isSidebarCompact.wrappedValue = false
                }
                sidebarSearchRequest += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleAppSidebar)) { _ in
            guard isCommandTarget else { return }
            DispatchQueue.main.async {
                if layout == .tabbed {
                    withAnimation(AppTheme.Animations.drawer) { isTabbedSidebarVisible.toggle() }
                } else {
                    isSidebarCompact.wrappedValue = !isSidebarCompact.wrappedValue
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectAdjacentTab)) { note in
            guard isCommandTarget, let step = note.object as? Int else { return }
            // Without tabs, the next or previous chat in the sidebar's list.
            guard layout == .tabbed else {
                DispatchQueue.main.async { adjacentChatRequest = AdjacentChatRequest(step: step) }
                return
            }
            guard let id = ChatTabBar.tab(after: selectedConversationID, in: openTabIDs, step: step) else { return }
            DispatchQueue.main.async { select(id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectTabNumber)) { note in
            guard isCommandTarget, layout == .tabbed, let number = note.object as? Int,
                  let id = ChatTabBar.tab(number: number, in: openTabIDs) else { return }
            DispatchQueue.main.async { select(id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showTabPicker)) { _ in
            // Without tabs it's a quick way to any chat by name too.
            guard isCommandTarget else { return }
            DispatchQueue.main.async { showingTabPicker = true }
        }
    }

    // MARK: - Layouts

    private var classicLayout: some View {
        HStack(spacing: 0) {
            sidebar(isCompact: isSidebarCompact)
                .frame(width: CGFloat(liveSidebarWidth))

            resizer

            // Up to the window's top edge. The title bar over it was a strip
            // of its own that said the chat's name a second time.
            detailView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
        }
        .background(AppTheme.Colors.sidebarBackground)
    }

    private var tabbedLayout: some View {
        VStack(spacing: 0) {
            ChatTabBar(
                tabs: openTabs,
                activeID: selectedConversationID,
                isSidebarVisible: $isTabbedSidebarVisible,
                history: dataStore.conversationsForActiveProfile(),
                onSelect: { select($0) },
                onClose: closeTab,
                onNewTab: startNewConversation,
                onBrowseAll: { showingTabPicker = true },
                onCloseTabs: { keeping, closing in
                    // The kept tab first, so focus doesn't pass through tabs
                    // about to close.
                    select(keeping)
                    closing.forEach(closeTab)
                },
                onDropTab: { dragged, target in
                    // A new chat of another window, not sent yet, is only there.
                    guard draftConversations[dragged] != nil
                        || dataStore.conversations.contains(where: { $0.id == dragged }) else { return }
                    withAnimation(AppTheme.Animations.tab) {
                        openTabIDs = ChatTabBar.moving(dragged, onto: target, in: openTabIDs)
                    }
                    select(dragged)
                }
            )

            Divider()
                .overlay(AppTheme.Colors.divider)

            HStack(spacing: 0) {
                // The drawer slides rather than being inserted into the stack.
                // Keeping it mounted at its natural width and animating only
                // the *outer* frame is what makes this read like Finder's
                // sidebar: the content slides in from the left edge (hence
                // .trailing alignment) instead of squashing from zero width
                // while its labels reflow.
                HStack(spacing: 0) {
                    sidebar(isCompact: tabbedSidebarCompact)
                        .frame(width: tabbedSidebarTargetWidth)
                    resizer
                }
                .frame(
                    width: isTabbedSidebarVisible ? tabbedSidebarTargetWidth + resizerWidth : 0,
                    alignment: .trailing
                )
                .clipped()

                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Scoped here, not on the shell — see the note in `body`.
                    .animation(AppTheme.Animations.paneSwap, value: selectedConversationID)
            }
            .animation(AppTheme.Animations.drawer, value: isTabbedSidebarVisible)
        }
        // The tabs are the title bar: an empty strip of it was left over them.
        .ignoresSafeArea(.container, edges: .top)
        .background(AppTheme.Colors.backgroundSecondary)
    }

    private func sidebar(isCompact: Binding<Bool>) -> some View {
        SidebarView(
            selectedSelection: $selectedSelection,
            selectedConversationID: conversationSelection,
            isCompact: isCompact,
            dataStore: dataStore,
            aiManager: aiManager,
            profileStore: profileStore,
            generationService: generationService,
            onNewConversation: startNewConversation,
            searchRequest: sidebarSearchRequest,
            adjacentChatRequest: adjacentChatRequest
        )
    }

    /// The draggable divider between sidebar and chat. Shared by both layouts.
    private var resizer: some View {
        Rectangle()
            .fill(isHoveringResizer || isDraggingResizer ? AppTheme.Colors.accentPrimary : AppTheme.Colors.divider)
            .frame(width: isHoveringResizer || isDraggingResizer ? 3 : 1)
            .padding(.horizontal, isHoveringResizer || isDraggingResizer ? 4.5 : 5.5)
            .contentShape(Rectangle())
            // Declarative resize cursor — macOS shows/hides it as the
            // pointer enters/leaves the handle, with no manual push/pop
            // stack to leak if a hover-out event is ever dropped (e.g. the
            // window closing mid-hover).
            .pointerStyle(.columnResize)
            .onHover { hovering in
                // onHover now only drives the visual highlight, with a small
                // delay so brushing past the 1px handle doesn't flicker it.
                hoverTask?.cancel()
                if hovering {
                    hoverTask = Task {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isHoveringResizer = true
                        }
                    }
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isHoveringResizer = false
                    }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($isDraggingResizer) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        if dragStartWidth == nil { dragStartWidth = liveSidebarWidth }
                        let proposed = dragStartWidth! + Double(value.translation.width)
                        // The drawer has no compact form to snap into, so it
                        // stops at a readable width instead of the 70pt rail.
                        let floor: Double = layout == .tabbed ? tabbedSidebarMinWidth : 70
                        liveSidebarWidth = max(floor, min(proposed, maxSidebarWidth))
                    }
                    .onEnded { _ in
                        dragStartWidth = nil

                        // Only snap to the absolute minimum if they drop it very close to the edge
                        if layout == .classic, liveSidebarWidth < 100 {
                            withAnimation(AppTheme.Animations.spring) {
                                liveSidebarWidth = 70
                            }
                        }

                        // Persist only on drag end — avoids UserDefaults thrashing
                        persistedSidebarWidth = liveSidebarWidth
                    }
            )
    }

    @ViewBuilder
    private var detailView: some View {
        if let id = selectedConversationID {
            // A SINGLE ChatView branch, keyed by the conversation id. This is
            // deliberate: when the first message of a brand-new chat lands, the
            // conversation moves from `draftConversations` (in-memory) into
            // `dataStore`. If we branched the view on "is it in dataStore yet?",
            // SwiftUI would swap _ConditionalContent cases and tear down /
            // recreate ChatView — killing the in-flight streaming Task and its
            // `isStreaming` state, so the typing indicator never shows on the
            // first reply. One stable branch keeps the view (and its stream)
            // alive across that draft→persisted transition.
            //
            // Only the active tab is rendered. Keeping every open tab alive in
            // a ZStack would mark them all as "appeared", and ChatView clears
            // its unseen-reply badge on appear — every background tab would
            // silently mark itself read.
            BesidePage(isOpen: OpenPages.shared.chats.contains(id)) {
                ChatView(
                    aiManager: aiManager,
                    dataStore: dataStore,
                    generationService: generationService,
                    conversation: bindingForConversation(id)
                )
                .id(id)
            } page: {
                PagePane(conversation: bindingForConversation(id), aiManager: aiManager).id(id)
            }
            // Switching tabs swaps the whole pane. A plain crossfade — not a
            // slide — because the panes have no spatial relationship to each
            // other, and sliding would imply one.
            .transition(.opacity)
        } else {
            // No selection — auto-start a draft so the chat input is never
            // wired to a `.constant` binding (which would silently drop
            // sendMessage's writes and lose the user's first message).
            // Defer the state mutation to the next runloop tick so SwiftUI
            // doesn't trip the "Modifying state during view update" trap
            // if onAppear happens to fire during the same frame as the
            // parent's render.
            //
            // Only if nothing was selected meanwhile: at launch this pane
            // appears before the window restores its tabs, so an unconditional
            // draft landed on top of them and every launch opened on a blank
            // "New Chat" instead of the tab that was active.
            Color.clear
                .onAppear {
                    DispatchQueue.main.async {
                        if selectedConversationID == nil { startNewConversation() }
                    }
                }
        }
    }

    // MARK: - Tabs

    /// The open conversations, resolved for the strip. Drafts aren't in the
    /// data store yet, so they're resolved from `draftConversations`; ids that
    /// resolve to neither are dropped (the conversation was deleted).
    private var openTabs: [ChatTab] {
        openTabIDs.compactMap { id in
            if let stored = dataStore.conversations.first(where: { $0.id == id }) {
                // A freshly-saved conversation keeps its placeholder title until
                // the model names it — show the same "New Chat" the tab was
                // opened with rather than flashing "New Conversation".
                let isUnnamed = stored.title == "New Conversation"
                return ChatTab(
                    id: id,
                    title: isUnnamed ? "New Chat" : stored.title,
                    emoji: stored.displayEmoji,
                    isStreaming: generationService.isStreaming(id),
                    hasUnseenReply: generationService.hasUnseenReply(id)
                )
            }
            if let draft = draftConversations[id] {
                return ChatTab(
                    id: id,
                    title: draftTitle(of: draft),
                    emoji: draft.displayEmoji,
                    isStreaming: false,
                    hasUnseenReply: false
                )
            }
            return nil
        }
    }

    /// What was begun in a new chat names its tab: several of them all read
    /// "New Chat".
    private func draftTitle(of draft: Conversation) -> String {
        if draft.isTemporary { return "Temporary Chat" }
        return dataStore.unsentChats.contains { $0.id == draft.id } ? dataStore.unsentPreview(of: draft.id) : "New Chat"
    }

    /// The one way to change which conversation is on screen.
    ///
    /// Opening the tab and moving the selection MUST happen in a single call.
    /// They used to be split — selection here, tab opened later from
    /// `.onChange(of: selectedConversationID)` — which mutated `openTabIDs`
    /// during the processing of another state change. SwiftUI deferred that
    /// second mutation, so the strip rendered one interaction behind: clicking
    /// a chat showed nothing until the *next* click, and closing a tab looked
    /// like a no-op. Both writes in one transaction means one coherent render.
    private func select(_ id: UUID?) {
        if layout == .tabbed, let id, !openTabIDs.contains(id) {
            openTabIDs.append(id)
        }
        selectedConversationID = id
    }

    /// Selection binding handed to the sidebar, so its writes go through
    /// `select` rather than setting `selectedConversationID` behind our back.
    private var conversationSelection: Binding<UUID?> {
        Binding(
            get: { selectedConversationID },
            set: { select($0) }
        )
    }

    /// Closes a tab without touching the conversation — it stays in history and
    /// can be reopened from the sidebar or with ⇧⌘T.
    private func closeTab(_ id: UUID) {
        guard let index = openTabIDs.firstIndex(of: id) else { return }
        openTabIDs.remove(at: index)

        // A new chat too: what was typed in it was gone with the tab. One with
        // nothing in it is passed over when reopening. `draftConversations`
        // keeps it, for the chat to know as it goes whether it's temporary.
        recentlyClosedIDs.append(id)
        if recentlyClosedIDs.count > 20 { recentlyClosedIDs.removeFirst() }

        guard selectedConversationID == id else { return }
        if openTabIDs.isEmpty {
            // Closing the last tab leaves a blank window with no way back in,
            // so hand the user a fresh draft instead.
            startNewConversation()
        } else {
            // Fall to the tab that slid into this slot, or the new last one.
            selectedConversationID = openTabIDs[min(index, openTabIDs.count - 1)]
        }
    }

    /// ⇧⌘T. Skips ids whose conversation has since been deleted.
    private func reopenLastClosedTab() {
        guard layout == .tabbed else { return }
        while let id = recentlyClosedIDs.popLast() {
            // Opened again some other way: ⇧⌘T only went to its tab.
            guard !openTabIDs.contains(id) else { continue }
            guard dataStore.conversations.contains(where: { $0.id == id }) else {
                if openUnsent(id) { return }
                continue
            }
            // Through `select`, so the tab comes back too — setting the
            // selection alone showed the chat with no tab for it.
            select(id)
            return
        }
    }

    private func noteOpenChats() {
        let shown = Set((layout == .tabbed ? openTabIDs : []) + [selectedConversationID].compactMap { $0 })
        if dataStore.openChatIDs[windowToken] != shown { dataStore.openChatIDs[windowToken] = shown }
    }

    /// Goes on with a new chat that was typed in and not sent.
    @discardableResult
    private func openUnsent(_ id: UUID) -> Bool {
        guard let chat = dataStore.unsentChatsToOffer.first(where: { $0.id == id }) else { return false }
        draftConversations[id] = chat
        selectedSelection = SidebarSelection(for: chat)
        select(id)
        return true
    }

    /// Writes the strip to disk so the next launch can rebuild it.
    ///
    /// Drafts are skipped: an unsent conversation has nothing saved to restore
    /// from, so persisting its id would resurrect a tab pointing at nothing.
    private func persistOpenTabs() {
        guard layout == .tabbed else { return }
        // The other windows' tabs after them: each window saved its own over
        // the rest, and only those of the one changed last came back.
        let others = dataStore.openChatIDs.filter { $0.key != windowToken }.values.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        let elsewhere = dataStore.conversations.map(\.id).filter { others.contains($0) && !openTabIDs.contains($0) }
        let saved = openTabIDs.filter { id in
            dataStore.conversations.contains { $0.id == id }
        } + elsewhere
        UserDefaults.standard.set(saved.map(\.uuidString), forKey: Self.persistedTabsKey)

        let active = selectedConversationID.flatMap { id in
            saved.contains(id) ? id.uuidString : nil
        }
        UserDefaults.standard.set(active, forKey: Self.persistedActiveTabKey)
    }

    /// Rebuilds last session's strip. Ids are filtered against what the *active
    /// profile* can see, so a profile switch between launches can't reopen
    /// someone else's chats.
    ///
    /// Not in a second window: it opened with every tab of the first.
    private func restoreOpenTabs() {
        guard layout == .tabbed, openTabIDs.isEmpty, dataStore.openChatIDs.isEmpty else { return }

        let visible = Set(dataStore.conversationsForActiveProfile(includeArchived: true).map(\.id))
        let stored = (UserDefaults.standard.array(forKey: Self.persistedTabsKey) as? [String] ?? [])
            .compactMap(UUID.init(uuidString:))
            .filter { visible.contains($0) }
        guard !stored.isEmpty else { return }

        openTabIDs = stored

        let storedActive = UserDefaults.standard.string(forKey: Self.persistedActiveTabKey)
            .flatMap(UUID.init(uuidString:))
        selectedConversationID = stored.contains(where: { $0 == storedActive }) ? storedActive : stored.first
    }

    /// Drops tabs whose conversation was deleted (from the sidebar's context
    /// menu, or by clearing history), and re-anchors the selection if the
    /// deleted chat was the visible one.
    private func pruneDeletedTabs() {
        let live = Set(dataStore.conversations.map(\.id))
        guard layout == .tabbed else {
            // Deleted in another window or from Settings: the chat stayed on
            // screen, empty, and what was typed into it was lost to view.
            if let selected = selectedConversationID, !live.contains(selected), draftConversations[selected] == nil {
                selectedConversationID = nil
            }
            return
        }
        let survivors = openTabIDs.filter { live.contains($0) || draftConversations[$0] != nil }
        guard survivors.count != openTabIDs.count else { return }

        let neighbour = selectedConversationID.flatMap { ChatTabBar.neighbour(of: $0, in: openTabIDs, among: survivors) }
        openTabIDs = survivors
        recentlyClosedIDs.removeAll { !live.contains($0) && draftConversations[$0] == nil }

        guard let selected = selectedConversationID, !survivors.contains(selected) else { return }
        if let fallback = neighbour ?? survivors.last {
            selectedConversationID = fallback
        } else {
            startNewConversation()
        }
    }

    // MARK: - Conversations

    /// Builds the conversation binding for `id`, reading from dataStore first
    /// and falling back to the in-memory draft. The setter keeps the draft in
    /// sync (so writes within a single sendMessage call always see the latest
    /// state) and persists to dataStore once the conversation has any messages
    /// — which is also what keeps empty drafts out of the sidebar.
    private func bindingForConversation(_ id: UUID) -> Binding<Conversation> {
        Binding(
            get: {
                if let stored = dataStore.conversations.first(where: { $0.id == id }) {
                    return stored
                }
                if let draft = draftConversations[id] {
                    return draft
                }
                return Conversation(id: id)
            },
            set: { updated in
                let isPersisted = !updated.messages.isEmpty
                    || dataStore.conversations.contains(where: { $0.id == updated.id })
                if isPersisted {
                    dataStore.saveConversation(updated)
                    // Once it lives in the data store the in-memory draft is
                    // redundant — the getter reads the store first. Dropping it
                    // stops every later save from also rewriting a stale draft.
                    draftConversations.removeValue(forKey: updated.id)
                } else if draftConversations[updated.id] != nil {
                    draftConversations[updated.id] = updated
                }
            }
        )
    }

    /// Creates a draft conversation in @State and selects it. The draft is
    /// persisted to dataStore by the binding setter the moment the user sends
    /// the first message, so empty drafts never pollute the sidebar.
    ///
    /// In the tabbed layout this is also "new tab" — the selection change opens
    /// one via `select`.
    private func startNewConversation() {
        begin(selectedSelection.newConversation())
    }

    private func begin(_ chat: Conversation) {
        var newConversation = chat
        newConversation.profileID = profileStore.currentProfileID
        newConversation.isTemporary = FrontWindow.nextChatIsTemporary
        FrontWindow.nextChatIsTemporary = false
        // Draft first: `select` opens the tab, and `openTabs` can only resolve
        // the new id once `draftConversations` holds it.
        draftConversations[newConversation.id] = newConversation
        select(newConversation.id)
    }
}
