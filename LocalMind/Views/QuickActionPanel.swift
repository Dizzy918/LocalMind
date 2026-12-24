//
//  QuickActionPanel.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What the menu bar panel and the bubble show while nobody is signed in.
struct SignInNeeded: View {
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .accessibilityHidden(true)
            Text("Sign in to LocalMind to start asking.")
                .font(AppTheme.Typography.body)
                .foregroundStyle(AppTheme.Colors.textPrimary)
            Spacer()
            Button("Open LocalMind", action: onOpen)
                .controlSize(.small)
        }
        .padding(AppTheme.Spacing.lg)
    }
}

/// Floating menu bar panel for quick AI actions
struct QuickActionPanel: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let generationService: ChatGenerationService
    let profileStore: ProfileStore
    
    // Environment action to reliably reopen the main app window
    @Environment(\.openWindow) private var openWindow
    
    @State private var inputText = ""
    /// Which of the saved prompts offered for "/" Return takes.
    @State private var promptChoice = 0
    /// Shown in place of an answer: nothing on the clipboard, no backend.
    @State private var notice: String?
    @State private var showCopied = false
    
    /// The chat being shown. The chat itself is read from the store and its
    /// answer from the generation service, as the main window does: the panel
    /// used to keep a copy and answer on its own, without the chat's agent,
    /// model or project, and a failure left the question with no reply.
    @State private var chatID: UUID?
    
    @FocusState private var isInputFocused: Bool
    
    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode: Bool = true
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystemAppearance: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    
    // Dynamically finds the last active conversation — in the active
    // profile only, so the panel never offers to continue someone else's chat,
    // nor names a temporary one over whatever else is on screen.
    private var recentConversation: Conversation? {
        dataStore.conversationsForActiveProfile()
            .filter { !$0.messages.isEmpty && !$0.isTemporary && $0.title != "New Conversation" }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }
    
    /// The panel's chat; nil if it was deleted, or belongs to a profile no
    /// longer signed in.
    private var currentConversation: Conversation? {
        guard let chatID, dataStore.belongsToActiveProfile(chatID) else { return nil }
        return dataStore.conversations.first { $0.id == chatID }
    }

    private var offeredPrompts: [OfferedPrompt] {
        OfferedPrompt.matching(
            slashCommand: inputText, saved: dataStore.promptSnippets, servers: aiManager.mcpService?.availablePrompts ?? []
        )
    }

    private func take(_ prompt: OfferedPrompt) {
        inputText = ""
        prompt.take(from: aiManager.mcpService) {
            inputText = $0
            isInputFocused = true
            PromptBlanks.selectFirst(of: $0)
        }
    }

    private var isGenerating: Bool {
        guard let id = currentConversation?.id else { return false }
        return generationService.isStreaming(id)
    }

    /// The answer as shown and copied: reasoning models stream their thinking
    /// inside `<think>` tags, which belong in the main window's disclosure,
    /// not in a menu-bar answer.
    private var displayedResult: String {
        if let notice { return notice }
        guard let conversation = currentConversation else { return "" }
        if generationService.isStreaming(conversation.id) {
            let text = generationService.streamingText(conversation.id)
            let answer = text.strippingThinkBlocks
            return answer.isEmpty && text.contains("<think>") ? "Thinking…" : answer
        }
        return Self.lastReply(in: conversation)
    }

    /// What a chat is shown by: its last answer, or the question still
    /// waiting for one.
    static func lastReply(in conversation: Conversation) -> String {
        guard let last = conversation.messages.last else { return "" }
        return last.role == .user ? "You: \(last.content)\n\n(No answer yet)" : last.content.strippingThinkBlocks
    }

    /// The answer as Copy takes it, without a stopped answer's note, which
    /// used to be pasted along with it.
    private var copiedResult: String {
        guard notice == nil, let last = currentConversation?.messages.last, last.role == .assistant else { return displayedResult }
        return ConversationExport.copiedText(of: last).strippingThinkBlocks
    }

    var body: some View {
        // A chat started here with nobody signed in belonged to no one: it was
        // in no sidebar, and at the next launch went to whoever was signed in.
        if profileStore.isSignedIn {
            panel
        } else {
            SignInNeeded {
                openMainApp()
            }
            .frame(width: 450)
            .background(AppTheme.Colors.backgroundPrimary)
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            // Search / Input bar
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "sparkles")
                    .accessibilityHidden(true)
                    .font(.system(size: 18))
                    .foregroundStyle(isGenerating ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary)
                    .symbolEffect(.bounce, value: isGenerating)
                
                // Grows with a longer question, as the bubble's does. On one
                // line, all but its end was out of sight.
                TextField("Ask LocalMind...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .focused($isInputFocused)
                    .onChange(of: inputText.isEmpty) { _, isEmpty in
                        if !isEmpty { generationService.warmUp(for: currentConversation ?? Conversation(toolType: .chat)) }
                    }
                    .modifier(SavedPromptKeys(input: inputText, prompts: offeredPrompts, choice: $promptChoice))
                    .modifier(PromptBlankKeys(text: inputText, isFocused: isInputFocused))
                    .onSubmit {
                        let offered = offeredPrompts
                        if !offered.isEmpty {
                            take(offered[min(promptChoice, offered.count - 1)])
                            return
                        }
                        guard !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        processInput()
                    }
                
                // Its place is kept while there's nothing to clear: coming in
                // with the first letter, it narrowed the field, which went on
                // breaking lines at its old width, their ends cut off.
                let canClear = !inputText.isEmpty || chatID != nil || notice != nil
                Group {
                    Button {
                        // Keeps what has arrived in the saved chat, as Stop
                        // does; it was left with a question and no answer.
                        if isGenerating { stopGenerating() }
                        inputText = ""
                        notice = nil
                        chatID = nil // Reset for next time
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    .buttonStyle(.roomy)
                    .help("Clear")
                    .accessibilityLabel("Clear")
                }
                .opacity(canClear ? 1 : 0)
                .disabled(!canClear)
                .accessibilityHidden(!canClear)

                if isGenerating {
                    Button {
                        stopGenerating()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                    .buttonStyle(.roomy)
                    .help("Stop generating")
                    .accessibilityLabel("Stop generating")
                }
            }
            .padding(AppTheme.Spacing.lg)
            .background(AppTheme.Colors.backgroundSecondary)
            
            Divider().overlay(AppTheme.Colors.divider)

            if !offeredPrompts.isEmpty {
                SavedPromptList(prompts: offeredPrompts, choice: promptChoice, take: take)
                .padding(.bottom, AppTheme.Spacing.sm)
                .background(AppTheme.Colors.backgroundPrimary)
            }

            // Result area
            if !displayedResult.isEmpty || isGenerating {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    FittingScrollView(maxHeight: 360) {
                        // Formatted like the chat; plain Text showed the markdown.
                        Group {
                            if isGenerating, displayedResult.isEmpty, let chatID {
                                FirstWordWait(generationService: generationService, conversationID: chatID)
                            } else {
                                MessageMarkdownView(text: displayedResult)
                                    .environment(\.isTextArriving, isGenerating)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    
                    if !displayedResult.isEmpty && !isGenerating {
                        HStack(spacing: AppTheme.Spacing.lg) {
                            Spacer()
                            if currentConversation != nil {
                                Button(action: openInChat) {
                                    HStack(spacing: AppTheme.Spacing.xs) {
                                        Image(systemName: "bubble.left.and.bubble.right")
                                        Text("Open in Chat")
                                    }
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.Colors.textSecondary)
                                }
                                .buttonStyle(.roomy)
                                .help("Carry on with this chat in the main window")
                            }
                            Button {
                                #if os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(copiedResult, forType: .string)
                                #else
                                UIPasteboard.general.string = copiedResult
                                #endif
                                
                                showCopied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                    showCopied = false
                                }
                            } label: {
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    Image(systemName: showCopied ? "checkmark" : "doc.on.doc")
                                    Text(showCopied ? "Copied" : "Copy")
                                }
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(showCopied ? AppTheme.Colors.accentGreen : AppTheme.Colors.textSecondary)
                            }
                            .buttonStyle(.roomy)
                            .help("Copy the answer; right-click to copy it as plain text")
                            .contextMenu {
                                Button("Copy as Plain Text") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(
                                        MarkdownPlainText.convert(copiedResult), forType: .string)
                                }
                            }
                        }
                    }
                }
                .padding(AppTheme.Spacing.lg)
                .background(AppTheme.Colors.backgroundPrimary)
            } else {
                // Quick hints
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("QUICK ACTIONS")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .tracking(1.2)
                    
                    if let convo = recentConversation {
                        quickHint("Continue: \(convo.title)", icon: "arrow.uturn.forward") {
                            loadConversation(convo)
                            isInputFocused = true
                        }
                        
                        quickHint("Summarize this discussion", icon: "doc.text") {
                            loadConversation(convo)
                            inputText = "Please provide a brief summary of our discussion so far."
                            processInput()
                        }
                        
                        quickHint("Extract key takeaways", icon: "list.bullet") {
                            loadConversation(convo)
                            inputText = "What are the key takeaways and action items from this conversation?"
                            processInput()
                        }
                    }
                    // These went away for good after the first chat.
                    quickHint("Summarize copied text", icon: "doc.on.clipboard") {
                        if let clipboard = getClipboard() {
                            inputText = "Summarize this: " + clipboard
                            processInput()
                        } else {
                            notice = Self.nothingCopied
                        }
                    }

                    quickHint("Fix copied text\u{2019}s grammar", icon: "text.badge.checkmark") {
                        if let clipboard = getClipboard() {
                            inputText = "Fix the grammar and spelling of this text: " + clipboard
                            processInput()
                        } else {
                            notice = Self.nothingCopied
                        }
                    }

                    if recentConversation == nil {
                        quickHint("Draft a polite reply", icon: "envelope") {
                            inputText = "Draft a polite reply to this: "
                            isInputFocused = true
                        }
                    }
                }
                .padding(AppTheme.Spacing.lg)
                .background(AppTheme.Colors.backgroundPrimary)
            }
            
            FocusInProgress {
                Self.close()
                openWindow(id: "focus-timer")
                NSApp.activate()
            }

            Divider().overlay(AppTheme.Colors.divider)
            
            // Bottom Status / Settings Bar
            HStack(spacing: AppTheme.Spacing.md) {
                // App Options Menu
                Menu {
                    // Using a Thin Space (\u{2009}) to separate the l and M visually in system menus!
                    Button("Show Local\u{2009}Mind") {
                        openMainApp()
                    }
                    Divider()
                    Button("Quit Local\u{2009}Mind") {
                        #if os(macOS)
                        // Wrapping in async ensures the menu closes before we terminate
                        DispatchQueue.main.async {
                            NSApplication.shared.terminate(nil)
                        }
                        #endif
                    }
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                .accessibilityLabel("More")
                
                Button {
                    // Hold the appearance not on screen, leaving "Match System".
                    let stored = AppAppearance.opposite(of: colorScheme)
                        .storedValues(currentDarkMode: isDarkMode)
                    matchSystemAppearance = stored.matchSystem
                    isDarkMode = stored.isDarkMode
                } label: {
                    Image(systemName: colorScheme == .dark ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .buttonStyle(.roomy)
                .fixedSize()
                .help(colorScheme == .dark ? "Switch to light mode" : "Switch to dark mode")
                .accessibilityLabel(colorScheme == .dark ? "Switch to light mode" : "Switch to dark mode")
                
                // LM Studio's models too; only Ollama's could be chosen here.
                if !aiManager.allAvailableModelIDs.isEmpty {
                    // Bound to the manager, not to UserDefaults: the manager
                    // reads the default only at launch, so writing it here
                    // changed the picker and nothing else.
                    Picker("Model", selection: Binding(
                        get: { aiManager.defaultModelLabel(for: aiManager.currentBackend) ?? "" },
                        set: { newValue in
                            Task { await aiManager.selectModel(newValue, for: aiManager.currentBackend) }
                        }
                    )) {
                        ForEach(aiManager.allAvailableModelIDs, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 160)
                } else {
                    Text(aiManager.statusMessage)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                
                Spacer()
                
                if isGenerating {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(AppTheme.Colors.backgroundTertiary)
        }
        .frame(width: 450)
        // Its own height, for the window to follow as a question wraps.
        .fixedSize(horizontal: false, vertical: true)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            isInputFocused = true
            Task {
                if aiManager.currentService == nil {
                    await aiManager.detectAndConnect()
                }
            }
        }
        .background(TakesTypingAtOnce())
        // Esc did nothing, though it closes the bubble and every menu.
        .onExitCommand { Self.close() }
        // What one person was asking isn't left there for the next.
        .onChange(of: isGenerating) { wasGenerating, generating in
            // Quiet answers aren't announced for the panel; it does so itself.
            if wasGenerating, !generating, !displayedResult.isEmpty {
                AnswerNotifier.announce(displayedResult, in: "LocalMind")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileSignedOut)) { _ in
            inputText = ""
            notice = nil
            chatID = nil
        }
    }
    
    private func quickHint(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: icon)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .frame(width: 20)
                Text(title)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineLimit(1) // Prevents long topic names from breaking the UI
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(.vertical, AppTheme.Spacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    private func loadConversation(_ convo: Conversation) {
        notice = nil
        chatID = convo.id
    }
    
    private static let nothingCopied = "⚠️ There's no text on the clipboard. Copy some, then try again."

    /// The copied text; nil when there is none, or only spaces.
    private func getClipboard() -> String? {
        #if os(macOS)
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
        #else
        return UIPasteboard.general.string
        #endif
    }
    
    private func processInput() {
        guard aiManager.currentService != nil else {
            notice = "⚠️ AI backend is not available. Please check settings."
            return
        }
        
        let prompt = inputText
        inputText = "" // Clear the input text immediately
        notice = nil

        // Asking again mid-answer keeps what arrived so far instead of
        // dropping it.
        if isGenerating { stopGenerating() }

        var conversation = currentConversation ?? Conversation(toolType: .chat)
        conversation.messages.append(ChatMessage(role: .user, content: prompt))
        conversation.updateTitleIfNeeded()
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
        chatID = conversation.id
        generationService.start(conversationID: conversation.id, assistant: Self.assistant, quietly: true)
    }

    /// Answers here are read at a glance, so they're asked to be short.
    static let assistant = "You are a quick menu bar assistant. Provide very concise, direct answers. Do not use filler words."

    /// Stops the answer in progress and keeps what has arrived so far, both
    /// on screen and in the saved conversation.
    private func stopGenerating() {
        guard let id = currentConversation?.id else { return }
        generationService.stop(conversationID: id)
    }

    
    /// Puts the panel away as a click on its icon does. Closing its window
    /// instead would leave the icon lit, and the next click only unlit it.
    /// With another LocalMind window coming to the front, macOS leaves the
    /// panel open over it.
    static func close() {
        func button(in view: NSView) -> NSStatusBarButton? {
            (view as? NSStatusBarButton) ?? view.subviews.lazy.compactMap(button).first
        }
        guard NSApp.windows.contains(where: { window in
            window.isVisible && window.contentView.map { TakesTypingAtOnce.isIn($0) } == true
        }) else { return }
        NSApp.windows.lazy.compactMap { $0.contentView.flatMap(button) }.first?.performClick(nil)
    }

    /// Shows the panel's chat in the main window, to carry on there.
    private func openInChat() {
        guard let id = currentConversation?.id else { return }
        Self.close()
        NSApplication.shared.activate(ignoringOtherApps: true)
        if FrontWindow.token != nil {
            NotificationCenter.default.post(name: .openConversation, object: id)
        } else {
            // No main window to show it in: the one opened here shows it.
            FrontWindow.pendingConversationID = id
            openWindow(id: "main")
        }
    }

    private func openMainApp() {
        #if os(macOS)
        Self.close()
        NSApplication.shared.activate(ignoringOtherApps: true)
        // Uses SwiftUI environment API to guarantee the window opens, even if it was closed
        openWindow(id: "main")
        #endif
    }
}

/// Puts the cursor in the panel's field each time the panel opens. Its focus
/// state can't: it's set before the window is up, says true from then on, and
/// what was typed went nowhere until the field was clicked.
private struct TakesTypingAtOnce: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }

    /// Whether `view` is the panel's.
    static func isIn(_ view: NSView) -> Bool {
        view is Probe || view.subviews.contains { isIn($0) }
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // The window is kept and shown again, so moving into it happens
            // only the first time.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.takeTyping() }
                })
            }
            takeTyping()
        }

        private func takeTyping() {
            // After whatever is showing the window has finished with it.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let window = self?.window, window.isVisible else { return }
                if !window.isKeyWindow { window.makeKey() }
                // Leaves alone a field, or an answer's text, already in use.
                guard !(window.firstResponder is NSText), let root = window.contentView,
                      let field = Self.field(in: root) else { return }
                window.makeFirstResponder(field)
            }
        }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let found = field(in: child) { return found }
            }
            return nil
        }
    }
}
