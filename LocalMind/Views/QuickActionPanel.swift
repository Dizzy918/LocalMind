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

/// Floating menu bar panel for quick AI actions
struct QuickActionPanel: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore // Added to save conversations
    
    // Environment action to reliably reopen the main app window
    @Environment(\.openWindow) private var openWindow
    
    @State private var inputText = ""
    @State private var resultText = ""
    @State private var isGenerating = false
    @State private var currentTask: Task<Void, Never>?
    /// Identifies the generation that owns `isGenerating`. A cancelled run
    /// finishes after its replacement has started; without this check it
    /// would clear the spinner while the new answer is still streaming.
    @State private var activeRunID: UUID?
    @State private var showCopied = false
    
    @State private var currentConversation: Conversation?
    
    @FocusState private var isInputFocused: Bool
    
    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode: Bool = true
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystemAppearance: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    
    // Dynamically finds the last active conversation — in the active
    // profile only, so the panel never offers to continue someone else's chat.
    private var recentConversation: Conversation? {
        dataStore.conversationsForActiveProfile()
            .filter { !$0.messages.isEmpty && $0.title != "New Conversation" }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }
    
    /// The answer as shown and copied: reasoning models stream their thinking
    /// inside `<think>` tags, which belong in the main window's disclosure,
    /// not in a menu-bar answer.
    private var displayedResult: String {
        let answer = resultText.strippingThinkBlocks
        if answer.isEmpty && isGenerating && resultText.contains("<think>") {
            return "Thinking…"
        }
        return answer
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search / Input bar
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18))
                    .foregroundStyle(isGenerating ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary)
                    .symbolEffect(.bounce, value: isGenerating)
                
                TextField("Ask LocalMind...", text: $inputText)
                    .textFieldStyle(.plain)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .focused($isInputFocused)
                    .onSubmit {
                        guard !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        // Asking again mid-answer keeps what arrived so far
                        // instead of dropping it.
                        if isGenerating { stopGenerating() }
                        processInput()
                    }
                
                if !inputText.isEmpty || !resultText.isEmpty {
                    Button {
                        // Keeps what has arrived in the saved chat, as Stop
                        // does; it was left with a question and no answer.
                        if isGenerating { stopGenerating() }
                        inputText = ""
                        resultText = ""
                        currentConversation = nil // Reset for next time
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear")
                    .accessibilityLabel("Clear")
                }

                if isGenerating {
                    Button {
                        stopGenerating()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Stop generating")
                    .accessibilityLabel("Stop generating")
                }
            }
            .padding(AppTheme.Spacing.lg)
            .background(AppTheme.Colors.backgroundSecondary)
            
            Divider().overlay(AppTheme.Colors.divider)
            
            // Result area
            if !resultText.isEmpty || isGenerating {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ScrollView {
                        // Formatted like the chat; plain Text showed the markdown.
                        MessageMarkdownView(text: displayedResult)
                            .environment(\.isTextArriving, isGenerating)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 300)
                    
                    if !resultText.isEmpty && !isGenerating {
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
                                .buttonStyle(.plain)
                                .help("Carry on with this chat in the main window")
                            }
                            Button {
                                #if os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(displayedResult, forType: .string)
                                #else
                                UIPasteboard.general.string = displayedResult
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
                            .buttonStyle(.plain)
                            .help("Copy the answer; right-click to copy it as plain text")
                            .contextMenu {
                                Button("Copy as Plain Text") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(
                                        MarkdownPlainText.convert(displayedResult), forType: .string)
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
                    } else {
                        // Fallback actions if there's no chat history
                        quickHint("Summarize copied text", icon: "doc.text") {
                            if let clipboard = getClipboard() {
                                inputText = "Summarize this: " + clipboard
                                processInput()
                            } else {
                                resultText = Self.nothingCopied
                            }
                        }
                        
                        quickHint("Fix clipboard grammar", icon: "text.badge.checkmark") {
                            if let clipboard = getClipboard() {
                                inputText = "Fix the grammar and spelling of this text: " + clipboard
                                processInput()
                            } else {
                                resultText = Self.nothingCopied
                            }
                        }
                        
                        quickHint("Draft a polite reply", icon: "envelope") {
                            inputText = "Draft a polite reply to this: "
                            isInputFocused = true
                        }
                    }
                }
                .padding(AppTheme.Spacing.lg)
                .background(AppTheme.Colors.backgroundPrimary)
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
                .buttonStyle(.plain)
                .fixedSize()
                .help(colorScheme == .dark ? "Switch to light mode" : "Switch to dark mode")
                .accessibilityLabel(colorScheme == .dark ? "Switch to light mode" : "Switch to dark mode")
                
                if aiManager.currentBackend == .ollama && !aiManager.availableModels.isEmpty {
                    // Bound to the manager, not to UserDefaults: the manager
                    // reads the default only at launch, so writing it here
                    // changed the picker and nothing else.
                    Picker("Model", selection: Binding(
                        get: { aiManager.selectedOllamaModel },
                        set: { newValue in
                            Task { await aiManager.selectModel(newValue, for: .ollama) }
                        }
                    )) {
                        ForEach(aiManager.availableModels, id: \.name) { model in
                            Text(model.name).tag(model.name)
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
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            isInputFocused = true
            // Opened after a switch of profile: the last profile's answer
            // isn't shown to the next one.
            if !isGenerating, let id = currentConversation?.id, !dataStore.belongsToActiveProfile(id) {
                currentConversation = nil
                resultText = ""
            }
            Task {
                if aiManager.currentService == nil {
                    await aiManager.detectAndConnect()
                }
            }
        }
        // Quitting mid-answer keeps what has arrived, as Stop does.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if isGenerating { stopGenerating() }
        }
        // So does signing out: the answer doesn't carry on for the next person.
        .onReceive(NotificationCenter.default.publisher(for: .profileSignedOut)) { _ in
            if isGenerating { stopGenerating() }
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
        currentConversation = convo
        // Display the last AI response to give the user context
        if let lastAssistantMessage = convo.messages.last(where: { $0.role == .assistant }) {
            resultText = lastAssistantMessage.content
        } else if let lastUserMessage = convo.messages.last(where: { $0.role == .user }) {
            resultText = "You: \(lastUserMessage.content)\n\n(Waiting for reply...)"
        }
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
        guard let service = aiManager.currentService else {
            resultText = "⚠️ AI backend is not available. Please check settings."
            return
        }
        
        let prompt = inputText
        inputText = "" // Clear the input text immediately
        
        currentTask?.cancel()
        let runID = UUID()
        activeRunID = runID
        isGenerating = true

        // The chat may have moved on in the main window since this panel
        // last touched it, or been deleted. Build on the stored copy: saving
        // the panel's old one would drop whatever was added there.
        refreshCurrentConversation()

        // If this is the start of a new interaction, clear out the result and initialize a conversation
        if currentConversation == nil {
            resultText = ""
            currentConversation = Conversation(toolType: .chat)
        } else {
            // Clear the last answer so the new one doesn't run on from it. An
            // error used to be left there, with the next answer added to it.
            resultText = ""
        }
        
        // Save the user's message to the conversation
        let userMessage = ChatMessage(role: .user, content: prompt)
        currentConversation?.messages.append(userMessage)
        currentConversation?.updateTitleIfNeeded()
        currentConversation?.updatedAt = Date()
        
        if let convo = currentConversation {
            dataStore.saveConversation(convo)
        }
        
        currentTask = Task {
            defer {
                if activeRunID == runID {
                    isGenerating = false
                    activeRunID = nil
                }
            }
            do {
                // Pass the full conversation history to the model so it remembers the context
                // As the main window sends it: the recent messages that fit
                // the context window, without failure notices or stop notes.
                // A long chat continued here used to be sent whole.
                //
                // Likewise the profile's Personal Context and, when they're
                // on for chats, the user's documents: this is saved as a chat
                // like any other, but used to be answered without either.
                var systemPrompt = "You are a quick menu bar assistant. Provide very concise, direct answers. Do not use filler words."
                let personalContext = ProfileStore.currentPersonalContext()
                if !personalContext.isEmpty {
                    systemPrompt = personalContext + "\n\n---\n\n" + systemPrompt
                }
                var sources: [MessageSource] = []
                if UserDefaults.standard.bool(forKey: "useKnowledgeBase") {
                    let hits = await KnowledgeBaseStore.shared.retrieve(ChatGenerationService.retrievalQuery(from: prompt))
                    guard !Task.isCancelled else { return }
                    systemPrompt = KnowledgeHit.grounding(systemPrompt, in: hits)
                    sources = hits.map(\.source)
                }
                let contextLimit = UserDefaults.standard.integer(forKey: "contextMessageLimit")
                var window = aiManager.aiParameters.contextLength ?? 4096
                if service.backend == .appleFoundationModels { window = min(window, 4096) }
                let history = ChatGenerationService.selectContext(
                    messages: currentConversation?.messages ?? [userMessage],
                    maxMessages: contextLimit > 0 ? contextLimit : 10,
                    tokenBudget: max(512, window - TokenEstimator.estimate(systemPrompt) - 1024)
                ).included
                    .filter { !$0.isFailureNotice }
                    .map(\.forModel)
                let started = Date()
                
                // The quick panel is the fastest way into the app, so it gets
                // tools too — a menu-bar ask that can't check the calendar or
                // read a file is a lesser assistant than the same question
                // typed in the main window.
                let outcome = try await aiManager.streamChatWithTools(
                    service: service,
                    messages: history,
                    systemPrompt: systemPrompt,
                    modelOverride: nil,
                    parameters: aiManager.aiParameters,
                    tools: aiManager.tools(for: nil),
                    shouldContinue: { !Task.isCancelled },
                    onDelta: { delta in
                        if activeRunID == runID { resultText += delta }
                    }
                )

                // When finished generating, save the AI's response to the
                // conversation — the answer as content and the thinking as
                // reasoning, the way the main window saves it.
                guard !Task.isCancelled else { return }
                refreshCurrentConversation()
                let (reasoning, answer) = outcome.text.separatingThinkBlocks
                if answer.isEmpty {
                    resultText = ChatGenerationService.emptyAnswerNotice(hadReasoning: reasoning != nil)
                    return
                }
                var aiMessage = ChatMessage(role: .assistant, content: answer)
                aiMessage.reasoning = reasoning
                aiMessage.modelUsed = aiManager.defaultModelLabel(for: service.backend)
                if !outcome.toolRuns.isEmpty { aiMessage.toolRuns = outcome.toolRuns }
                if !sources.isEmpty { aiMessage.sources = sources }
                aiMessage.promptTokens = outcome.usage?.promptTokens
                aiMessage.completionTokens = outcome.usage?.completionTokens
                // Timed like a chat answer, so the panel's answers show their
                // speed and count in usage statistics.
                let seconds = Date().timeIntervalSince(started)
                aiMessage.generationSeconds = seconds
                aiMessage.tokensPerSecond = ChatGenerationService.tokensPerSecond(
                    usage: outcome.usage, wallSeconds: seconds, displayText: outcome.displayText
                )
                if outcome.usage?.reachedLengthLimit == true { aiMessage.stoppedAtLengthLimit = true }
                // Deleted while it answered: show the answer, don't bring
                // the chat back.
                guard currentConversation != nil else { return }
                currentConversation?.messages.append(aiMessage)
                currentConversation?.updatedAt = Date()

                if let convo = currentConversation {
                    dataStore.saveConversation(convo)
                }
            } catch {
                if !Task.isCancelled {
                    resultText += "\n\n⚠️ Error: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Stops the answer in progress and keeps what has arrived so far, both
    /// on screen and in the saved conversation.
    private func stopGenerating() {
        currentTask?.cancel()
        currentTask = nil
        activeRunID = nil
        isGenerating = false

        // The stored copy, even when its profile has just signed out: what
        // the answer had is kept in that profile's own chat.
        if let id = currentConversation?.id {
            currentConversation = dataStore.conversations.first { $0.id == id }
        }
        defer { refreshCurrentConversation() }
        let (reasoning, answer) = resultText.separatingThinkBlocks
        guard !answer.isEmpty, currentConversation?.messages.last?.role == .user else { return }
        var partial = ChatMessage(role: .assistant, content: answer)
        partial.reasoning = reasoning
        if let backend = aiManager.currentService?.backend {
            partial.modelUsed = aiManager.defaultModelLabel(for: backend)
        }
        currentConversation?.messages.append(partial)
        currentConversation?.updatedAt = Date()
        if let convo = currentConversation {
            dataStore.saveConversation(convo)
        }
    }

    /// Swaps the panel's copy of its chat for the stored one, or drops it if
    /// the chat was deleted or belongs to a profile no longer signed in.
    private func refreshCurrentConversation() {
        guard let id = currentConversation?.id else { return }
        currentConversation = dataStore.belongsToActiveProfile(id)
            ? dataStore.conversations.first { $0.id == id }
            : nil
    }

    
    /// Shows the panel's chat in the main window, to carry on there.
    private func openInChat() {
        guard let id = currentConversation?.id else { return }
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
        NSApplication.shared.activate(ignoringOtherApps: true)
        // Uses SwiftUI environment API to guarantee the window opens, even if it was closed
        openWindow(id: "main")
        #endif
    }
}
