//
//  ChatView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import PDFKit
import WebKit
#endif

/// Full chat interface with streaming AI responses
struct ChatView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let generationService: ChatGenerationService
    @Binding var conversation: Conversation

    @State private var inputText = ""
    @State private var scrollProxy: ScrollViewProxy?
    /// Whether the newest text stays in view. Scrolling up to read stops it,
    /// so an answer coming in doesn't pull the chat back down a token at a
    /// time; scrolling back down, sending, or the jump button resumes it.
    @State private var isFollowingLatest = true

    /// Streaming state lives in the generation service (keyed by conversation
    /// ID) so an in-flight answer survives switching conversations.
    private var isStreaming: Bool {
        generationService.isStreaming(conversation.id)
    }

    
    // Vision / Drop states
    @State private var attachedImages: [Data] = []
    /// Whether the attached picture took another's place in this message.
    @State private var hasTooManyPictures = false
    /// Which of the prompts offered for a "/" Return takes.
    @State private var slashChoice = 0
    /// Files' text waiting to go with the next message, shown as chips.
    @State private var pendingAttachments: [ComposerAttachment] = []
    @State private var tokenCounter = ConversationTokenCounter()
    @State private var dayDividerCache = ChatDayDividers()
    @State private var isTargetedByDrop = false
    @State private var isProcessingImage = false
    /// Name of a dropped or picked document being read into the message.
    @State private var readingAttachmentName: String?
    
    // Prompt History state (0 means current empty input, 1 means last sent message, etc.)
    @State private var historyOffset: Int = 0
    
    // Voice Dictation
    @State private var voiceManager = VoiceManager()
    @AppStorage("autoReadResponses") private var readsAnswersAloud = false
    @State private var preDictationText = "" // Saves text that existed before hitting record
    /// Whether the composer's mic started the current recording. Voice Mode
    /// shares the VoiceManager, and its utterances used to pile up in the
    /// message box behind the sheet.
    @State private var isDictating = false
    /// What dictation last put in the box, so the recognizer's final words
    /// (they arrive just after Stop) land only if the user hasn't typed since.
    @State private var dictatedInput: String?

    // Draft Recovery
    @State private var draftSaveTask: Task<Void, Never>?

    // System prompt editor
    @State private var showingSystemPromptEditor = false
    @State private var isRenaming = false
    @State private var renameText = ""

    // Per-conversation model & generation parameters
    @State private var showingModelSettings = false
    // Live slider value, committed to the conversation only on release so a
    // drag doesn't trigger a disk write on every tick.
    @State private var tempDraft: Double = AIParameters.default.temperature

    // Side-by-side "compare with another model" sheet
    @State private var comparison: ModelComparisonRequest?

    // Conversation branches (versions saved on edit/regenerate)
    @State private var showingBranches = false

    // Knowledge base ("chat with your documents")
    @State private var showingKnowledgeBase = false
    @AppStorage("useKnowledgeBase") private var useKnowledgeBase = false

    // Agent Team — run several agents against one prompt in parallel
    @State private var showingAgentTeam = false

    // Pipeline runner launched from the agent menu
    @State private var runningPipeline: AgentPipeline?

    // Hands-free voice conversation
    @State private var showingVoiceMode = false

    // In-conversation search (⌘F)
    @State private var isChatSearching = false
    @State private var chatSearchQuery = ""
    @State private var currentMatchIndex = 0
    @FocusState private var isChatSearchFocused: Bool

    // Prompt library (saved snippets, inserted from the input bar)
    @State private var showingSnippets = false
    /// A saved prompt waiting on "Delete?".
    @State private var snippetPendingDeletion: PromptSnippet?
    @State private var newSnippetTitle = ""

    @Environment(\.openSettings) private var openSettingsAction
    /// .key in the window menu commands are meant for.
    @Environment(\.controlActiveState) private var controlActiveState
    /// The window's: Edit → Undo Delete Message puts a deleted message back.
    @Environment(\.undoManager) private var undoManager

    // One-time onboarding hint shown on the empty welcome screen.
    @AppStorage("hasSeenWelcomeHint") private var hasSeenWelcomeHint = false

    @FocusState private var isInputFocused: Bool
    @AppStorage(MessageTextSize.storageKey) private var storedTextSize = MessageTextSize.standard
    @Environment(\.messageTextSize) private var textSize

    var body: some View {
        ZStack {
            // Invisible background buttons for Up / Down prompt history
            Button("") { navigateHistory(up: true) }
                .keyboardShortcut(.upArrow, modifiers: [])
                .opacity(0)
            
            Button("") { navigateHistory(up: false) }
                .keyboardShortcut(.downArrow, modifiers: [])
                .opacity(0)
            
            // Invisible background button to catch Cmd+V for Images
            Button("") { pasteImageFromClipboard() }
                .keyboardShortcut("v", modifiers: .command)
                .opacity(0)

            // Cmd+F opens in-conversation search
            Button("") { openChatSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)

            // ⌘L puts the cursor back in the message box, from a message,
            // the find field or anywhere else in the chat.
            Button("") { isInputFocused = true }
                .keyboardShortcut("l", modifiers: .command)
                .opacity(0)

            // ⌘G and ⇧⌘G go to the next and previous match, as across macOS.
            Button("") { if isChatSearching { stepMatch(1) } }
                .keyboardShortcut("g", modifiers: .command)
                .opacity(0)

            Button("") { if isChatSearching { stepMatch(-1) } }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .opacity(0)

            // ⌘. stops an answer, as it stops things across macOS.
            Button("") { if isStreaming { stopStreaming() } }
                .keyboardShortcut(".", modifiers: .command)
                .opacity(0)

            // ⌘R asks again for the last answer; ⇧⌘C copies it.
            Button("") { regenerateLastAnswer() }
                .keyboardShortcut("r", modifiers: .command)
                .opacity(0)

            Button("") { copyLastAnswer() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .opacity(0)

            // View → Bigger Text is ⌘+, which takes Shift on most keyboards;
            // ⌘= does the same, as in Safari and TextEdit.
            Button("") { storedTextSize = MessageTextSize.bigger(than: storedTextSize) }
                .keyboardShortcut("=", modifiers: .command)
                .opacity(0)
            
            VStack(spacing: 0) {
                if conversation.messages.isEmpty && !isStreaming {
                    // Centered welcome layout — input in the middle like ChatGPT/Claude
                    welcomeLayout
                } else {
                    chatHeader
                    Divider().overlay(AppTheme.Colors.divider)
                    if isChatSearching {
                        chatSearchBar
                        Divider().overlay(AppTheme.Colors.divider)
                    }
                    messagesArea
                    inputBar
                }
            }
            .background(AppTheme.Colors.backgroundPrimary)
            // The window is named after the chat in it, so windows can be
            // told apart in the Window menu, Mission Control and ⌘`.
            .navigationTitle(conversation.messages.isEmpty ? "LocalMind" : conversation.title)
            // Global drop zone for the entire chat view
            .onDrop(of: [.fileURL, .image, .url], isTargeted: $isTargetedByDrop) { providers in
                // Files first, so a dropped Word or PDF document is read the
                // way the knowledge base reads it; image data (dragged out of
                // a browser, say) has no file behind it.
                let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
                if !fileProviders.isEmpty {
                    for provider in fileProviders {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            Task { @MainActor in attachFile(at: url) }
                        }
                    }
                    return true
                }
                if let provider = providers.first(where: { $0.canLoadObject(ofClass: NSImage.self) }) {
                    isProcessingImage = true // Show loading indicator
                    provider.loadObject(ofClass: NSImage.self) { image, _ in
                        let nsImage = image as? NSImage
                        Task { @MainActor in
                            if let nsImage { attachPicture(nsImage) }
                            self.isProcessingImage = false
                        }
                    }
                    return true
                }
                // A link dragged out of a browser: the page's text is
                // attached, as a dropped file's is.
                let linkProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
                if !linkProviders.isEmpty {
                    for provider in linkProviders {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url, url.scheme == "http" || url.scheme == "https" else { return }
                            Task { @MainActor in attachWebPage(url) }
                        }
                    }
                    return true
                }
                return false
            }
            .overlay {
                if isTargetedByDrop {
                    ZStack {
                        Color.black.opacity(0.8)
                        VStack(spacing: AppTheme.Spacing.md) {
                            Image(systemName: "doc.badge.plus")
                                .accessibilityHidden(true)
                                .font(.system(size: 64))
                                .foregroundStyle(AppTheme.Colors.accentPrimary)
                            Text("Drop an image, document or web link")
                                .font(AppTheme.Typography.title)
                                .foregroundStyle(AppTheme.Colors.textPrimary)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .onAppear {
            // This view shows tool-approval prompts; while none is on screen
            // the MCP service shows them as standalone alerts.
            aiManager.mcpService?.approvalPresenters += 1
            restoreDraft()
            if conversation.messages.isEmpty {
                for file in FrontWindow.takeOpenedFiles() { attachFile(at: file) }
            }
            startPendingFind()
            generationService.markSeen(conversation.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isInputFocused = true
            }
        }
        .onDisappear {
            if let mcp = aiManager.mcpService {
                mcp.approvalPresenters = max(0, mcp.approvalPresenters - 1)
            }
            saveDraftNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveDraftNow()
            generationService.keepWaitingAsDrafts()
        }
        .onReceive(NotificationCenter.default.publisher(for: .findInConversation)) { note in
            // The chat was already open when it was picked from a search.
            guard note.object as? UUID == conversation.id else { return }
            startPendingFind()
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportConversation)) { note in
            guard controlActiveState == .key, !conversation.messages.isEmpty,
                  let raw = note.object as? String, let format = ExportFormat(rawValue: raw) else { return }
            exportChat(as: format)
        }
        .onReceive(NotificationCenter.default.publisher(for: .renameConversation)) { _ in
            guard controlActiveState == .key else { return }
            beginRenaming()
        }
        .onReceive(NotificationCenter.default.publisher(for: .printConversation)) { _ in
            // Every window's chat hears it; the one in the key window prints.
            guard controlActiveState == .key else { return }
            printChat()
        }
        .onChange(of: conversation.messages.count) { oldCount, newCount in
            // A background generation just delivered into the visible chat.
            generationService.markSeen(conversation.id)
            // Voice Mode reads its own answers; speaking here too would
            // restart the same utterance and could reopen its mic mid-answer.
            if newCount > oldCount, !showingVoiceMode,
               let last = conversation.messages.last, last.isNewAnswer(), readsAnswersAloud || voiceManager.isReadingAlong {
                voiceManager.follow(last.content, isWhole: true)
            }
        }
        .onChange(of: pendingAttachments) { _, newValue in
            let key = DataStore.draftAttachmentsKey(for: conversation.id)
            if newValue.isEmpty || conversation.isTemporary {
                UserDefaults.standard.removeObject(forKey: key)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
        .onChange(of: attachedImages) { _, newValue in
            // As the text and files are: a picture was gone after a look at
            // another chat.
            let key = DataStore.draftImageKey(for: conversation.id)
            if newValue.isEmpty || conversation.isTemporary {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(newValue, forKey: key)
            }
        }
        .onChange(of: inputText) { _, newValue in
            slashChoice = 0
            if !newValue.isEmpty { generationService.warmUp(for: conversation) }
            // Capture the conversation id NOW, not inside the task. If the
            // user switches chats within the 2s debounce window, the binding
            // will resolve to a different conversation by the time the task
            // fires — and we'd overwrite the wrong draft key.
            let conversationID = conversation.id
            draftSaveTask?.cancel()
            guard !conversation.isTemporary else { return }
            draftSaveTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                // An emptied box clears the draft rather than saving "".
                if newValue.isEmpty {
                    UserDefaults.standard.removeObject(forKey: DataStore.draftKey(for: conversationID))
                } else {
                    UserDefaults.standard.set(newValue, forKey: DataStore.draftKey(for: conversationID))
                }
            }
        }
        .sheet(item: $comparison) { request in
            ModelCompareView(
                request: request,
                aiManager: aiManager,
                generationService: generationService,
                candidateModels: aiManager.allAvailableModelIDs,
                onReplace: { newText, details in
                    if let idx = conversation.messages.firstIndex(where: { $0.id == request.messageID }) {
                        // The answer moves to its own text field and its
                        // reasoning to the disclosure, like any other answer.
                        // It's added as a new version: it used to overwrite
                        // the original, which was then gone for good.
                        // With its own sources, and none of the tools the
                        // original ran.
                        let (reasoning, answer) = newText.separatingThinkBlocks
                        var details = details
                        details.reasoning = reasoning
                        conversation.messages[idx] = conversation.messages[idx]
                            .addingVersion(answer, details: details)
                        conversation.updatedAt = Date()
                    }
                    comparison = nil
                },
                onClose: { comparison = nil }
            )
        }
        // Tool-call approval gate. The MCP service publishes a pending request
        // while a generation is blocked waiting on the user's decision.
        .alert(
            "Allow tool call?",
            isPresented: Binding(
                get: { aiManager.mcpService?.pendingApproval != nil },
                // Dismissal is driven by the buttons (which clear the pending
                // request); a no-op setter avoids resolving the continuation twice.
                set: { _ in }
            ),
            presenting: aiManager.mcpService?.pendingApproval
        ) { request in
            // Return answers with Deny: this appears while people are typing,
            // and sending the next message used to run the tool instead.
            Button("Allow once") { request.respond(.allowOnce) }
            Button("Always allow this tool") { request.respond(.allowAlways) }
            Button("Deny", role: .cancel) { request.respond(.deny) }
                .keyboardShortcut(.defaultAction)
        } message: { request in
            Text(request.message)
        }
        .sheet(isPresented: $showingKnowledgeBase) {
            KnowledgeBaseView(store: KnowledgeBaseStore.shared, dataStore: dataStore) {
                showingKnowledgeBase = false
            }
        }
        .sheet(isPresented: $showingAgentTeam) {
            AgentTeamView(
                aiManager: aiManager,
                dataStore: dataStore,
                onClose: { showingAgentTeam = false }
            )
        }
        .sheet(item: $runningPipeline) { pipeline in
            PipelineRunnerView(
                pipeline: pipeline,
                aiManager: aiManager,
                dataStore: dataStore,
                onClose: { runningPipeline = nil }
            )
        }
        .sheet(isPresented: $showingVoiceMode) {
            VoiceModeView(
                aiManager: aiManager,
                generationService: generationService,
                voiceManager: voiceManager,
                conversation: $conversation,
                dataStore: dataStore,
                onClose: { showingVoiceMode = false }
            )
        }
    }

    // MARK: - Agents

    /// The agent persona assigned to this conversation, if any.
    private var currentAgent: Agent? {
        dataStore.agent(withID: conversation.agentID)
    }

    /// Menu for assigning an agent to this conversation, launching the Agent
    /// Team panel, or jumping to agent management in Settings.
    private var agentPicker: some View {
        Menu {
            if dataStore.agents.count >= 2 {
                Toggle(isOn: Binding(
                    get: { conversation.autoRouteAgent },
                    set: { enabled in
                        conversation.autoRouteAgent = enabled
                        conversation.updatedAt = Date()
                    }
                )) {
                    Label("Auto — route each message to the best agent", systemImage: "sparkles")
                }
                Divider()
            }

            Picker("Agent", selection: Binding(
                get: { conversation.agentID },
                set: { newValue in
                    conversation.agentID = newValue
                    conversation.updatedAt = Date()
                }
            )) {
                Text("Default assistant").tag(UUID?.none)
                ForEach(dataStore.agents) { agent in
                    Text("\(agent.emoji) \(agent.name)").tag(Optional(agent.id))
                }
            }
            .pickerStyle(.inline)
            .disabled(conversation.autoRouteAgent)

            Divider()

            Button {
                showingAgentTeam = true
            } label: {
                Label("Ask multiple agents…", systemImage: "person.3")
            }

            if !dataStore.pipelines.isEmpty {
                Menu {
                    ForEach(dataStore.pipelines) { pipeline in
                        Button("\(pipeline.emoji) \(pipeline.name)") {
                            runningPipeline = pipeline
                        }
                    }
                } label: {
                    Label("Run pipeline", systemImage: "link")
                }
            }

            Button {
                UserDefaults.standard.set(SettingsView.SettingsTab.agents.rawValue,
                                          forKey: SettingsView.deepLinkTabKey)
                openSettingsAction()
                #if os(macOS)
                NSApp.activate()
                #endif
            } label: {
                Label("Manage agents…", systemImage: "gearshape")
            }
        } label: {
            HStack(spacing: 4) {
                if conversation.autoRouteAgent {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    Text("Auto")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                } else if let agent = currentAgent {
                    Text(agent.emoji)
                        .font(.system(size: 12))
                    Text(agent.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .lineLimit(1)
                } else {
                    Image(systemName: "person.crop.circle.dashed")
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Agent")
        .accessibilityValue(conversation.autoRouteAgent ? "Automatic" : currentAgent?.name ?? "None")
        .help(conversation.autoRouteAgent
              ? "Each message is routed to the best-fitting agent"
              : (currentAgent.map { "\($0.name) is answering this conversation — \(aiManager.resolvedModelDescription(for: $0))" }
                 ?? "Assign an agent to this conversation"))
    }

    // MARK: - Chat Header

    private var chatHeader: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Text(conversation.title)
                .font(AppTheme.Typography.headline)
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .lineLimit(1)
                .onTapGesture(count: 2) { beginRenaming() }
                // A double-click isn't something VoiceOver can do.
                .accessibilityAction(named: "Rename") { beginRenaming() }
                .contextMenu {
                    Button("Rename…") { beginRenaming() }
                    Button("Duplicate") {
                        let copy = dataStore.duplicateConversation(conversation)
                        NotificationCenter.default.post(name: .openConversation, object: copy.id)
                    }
                    Button(conversation.isPinned ? "Unpin" : "Pin to Top") {
                        dataStore.togglePin(conversation)
                    }
                }
                .help("Double-click to rename")
                .alert("Rename Chat", isPresented: $isRenaming) {
                    TextField("Name", text: $renameText)
                    Button("Rename") { rename(to: renameText) }
                    Button("Cancel", role: .cancel) {}
                }

            if conversation.isTemporary {
                Menu {
                    Text(Self.temporaryNote)
                    Button("Keep This Chat") { dataStore.keepConversation(conversation) }
                } label: {
                    Label("Temporary", systemImage: "hourglass")
                        .font(AppTheme.Typography.captionSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(Self.temporaryNote)
            }

            if !conversation.messages.isEmpty {
                let contextNote = TokenEstimator.contextNote(
                    tokens: tokenCounter.tokens(in: conversation.messages),
                    window: aiManager.contextWindow(of: chatModel),
                    isAdjustable: aiManager.currentBackend != .appleFoundationModels,
                    server: aiManager.currentBackend == .openAICompatible && aiManager.knownWindow(of: nil, model: chatModel) != nil
                        ? aiManager.openAIServerName : nil,
                    isModelsLimit: aiManager.isAtModelsLimit(chatModel)
                )
                Text(tokenCountLabel)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(contextNote == nil ? AppTheme.Colors.textTertiary : AppTheme.Colors.statusWarning)
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.vertical, 2)
                    .background {
                        Capsule()
                            .fill(contextNote == nil ? AppTheme.Colors.backgroundTertiary.opacity(0.6) : AppTheme.Colors.statusWarning.opacity(0.12))
                    }
                    .help(contextNote ?? "Approximate token count for this conversation")
            }

            Spacer()

            // Branch navigator — only appears once the chat has forked at least
            // once (an edit or regenerate saved a previous version).
            if !conversation.branches.isEmpty {
                Button {
                    showingBranches = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 13))
                        Text("\(conversation.branches.count)")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Earlier versions of this conversation")
                .popover(isPresented: $showingBranches, arrowEdge: .bottom) {
                    branchListPopover
                }
            }

            // Agent persona for this conversation.
            agentPicker

            // Hands-free voice conversation.
            Button {
                voiceManager.stopRecording()
                isDictating = false
                showingVoiceMode = true
            } label: {
                Image(systemName: "waveform.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Hands-free voice mode")
            .accessibilityLabel("Voice mode")

            // Knowledge base — "chat with your documents". Filled when active.
            Button {
                showingKnowledgeBase = true
            } label: {
                Image(systemName: useKnowledgeBase ? "books.vertical.fill" : "books.vertical")
                    .font(.system(size: 14))
                    .foregroundStyle(useKnowledgeBase ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help(useKnowledgeBase ? "Your documents are being used in chats" : "Chat with your documents")
            .accessibilityLabel("Chat with your documents")
            .accessibilityValue(useKnowledgeBase ? "On" : "Off")

            // Per-conversation model & generation parameters. "cpu" reads as
            // "which model / how it generates" for this chat specifically.
            Button {
                showingModelSettings = true
            } label: {
                Image(systemName: "cpu")
                    .font(.system(size: 14))
                    .foregroundStyle(hasModelParamOverride ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary)
                    .symbolVariant(hasModelParamOverride ? .fill : .none)
            }
            .buttonStyle(.plain)
            .help(hasModelParamOverride ? "Custom model / temperature set for this conversation" : "Set model & temperature for this conversation")
            .accessibilityLabel("Model and temperature for this conversation")
            .popover(isPresented: $showingModelSettings, arrowEdge: .bottom) {
                modelSettingsPopover
            }

            // Per-conversation system-prompt override (left of export). Uses a
            // "tuning sliders" glyph so it reads as conversation behaviour /
            // custom instructions rather than a profile/account control.
            Button {
                showingSystemPromptEditor = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14))
                    .foregroundStyle(conversation.systemPromptOverride != nil ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary)
                    .symbolVariant(conversation.systemPromptOverride != nil ? .fill : .none)
            }
            .buttonStyle(.plain)
            .help(conversation.systemPromptOverride != nil ? "Custom instructions set for this conversation" : "Set custom instructions for this conversation")
            .accessibilityLabel("Custom instructions for this conversation")

            // Export menu — kept furthest right.
            Menu {
                Button {
                    exportChat(as: .markdown)
                } label: {
                    Label("Markdown (.md)", systemImage: "doc.text")
                }
                Button {
                    exportChat(as: .json)
                } label: {
                    Label("JSON (.json)", systemImage: "curlybraces")
                }
                Button {
                    exportChat(as: .plainText)
                } label: {
                    Label("Plain Text (.txt)", systemImage: "doc.plaintext")
                }
                Button {
                    exportChat(as: .html)
                } label: {
                    Label("HTML (.html)", systemImage: "globe")
                }
                Button {
                    exportChat(as: .pdf)
                } label: {
                    Label("PDF (.pdf)", systemImage: "doc.richtext")
                }
                Divider()
                Button {
                    printChat()
                } label: {
                    Label("Print…", systemImage: "printer")
                }
                Button {
                    // For pasting into notes or an email without a file.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(renderMarkdown(), forType: .string)
                } label: {
                    Label("Copy as Markdown", systemImage: "doc.on.doc")
                }
                Button {
                    // Answers without their asterisks and pound signs.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        ConversationExport.plainText(title: conversation.title, messages: conversation.messages),
                        forType: .string
                    )
                } label: {
                    Label("Copy as Plain Text", systemImage: "doc.plaintext")
                }
                // Mail, Messages, Notes and the rest of the share menu.
                ShareLink(
                    item: SharedConversation(title: conversation.title, messages: conversation.messages),
                    preview: SharePreview(conversation.title)
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(conversation.messages.isEmpty)
            .help("Export conversation")
            .accessibilityLabel("Export conversation")
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.sm)
        .sheet(isPresented: $showingSystemPromptEditor) {
            SystemPromptEditor(
                initial: conversation.systemPromptOverride ?? "",
                onSave: { newValue in
                    conversation.systemPromptOverride = newValue.isEmpty ? nil : newValue
                    showingSystemPromptEditor = false
                },
                onCancel: { showingSystemPromptEditor = false }
            )
        }
    }

    private func beginRenaming() {
        renameText = conversation.title
        isRenaming = true
    }

    /// A chat not yet sent stays unsaved; the name goes with it when it is.
    private func rename(to input: String) {
        guard let name = Conversation.chosenName(input) else { return }
        if conversation.messages.isEmpty {
            conversation.title = name
        } else {
            dataStore.renameConversation(conversation, to: name)
        }
    }

    /// Hybrid token estimate: word count × 1.33 for natural language,
    /// plus char/4 for non-word characters (punctuation, code symbols).
    /// Matches GPT-style BPE counts within ~10% for both prose and code.
    private var tokenCountLabel: String {
        let tokens = tokenCounter.tokens(in: conversation.messages)
        if tokens >= 1000 {
            return "\(String(format: "%.1f", Double(tokens) / 1000))k tokens"
        }
        return "\(tokens) tokens"
    }

    // MARK: - Per-conversation model & parameters

    /// True when this conversation pins its own model or temperature.
    private var hasModelParamOverride: Bool {
        conversation.modelOverride != nil || conversation.temperatureOverride != nil
    }

    /// Label for the backend's globally-selected model — shown as the
    /// "Default" option so the user knows what they fall back to.
    private var globalModelLabel: String {
        switch aiManager.currentBackend {
        case .ollama: return aiManager.selectedOllamaModel
        case .openAICompatible: return aiManager.selectedOpenAIModel
        case .appleFoundationModels: return "Apple Intelligence"
        case .none: return "—"
        }
    }

    /// Pins a model and/or temperature for this conversation only. Both follow
    /// the global settings until explicitly overridden; "Reset" clears them.
    /// Mutating `conversation` persists automatically via its binding setter.
    private var modelSettingsPopover: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Model & Parameters")
                    .font(AppTheme.Typography.headline)
                Text("Applies to this conversation only.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }

            if !aiManager.allAvailableModelIDs.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("MODEL")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .tracking(1.2)
                    Picker("Model", selection: Binding(
                        get: { conversation.modelOverride ?? "" },
                        set: { conversation.modelOverride = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Default (\(globalModelLabel))").tag("")
                        // Deleted since, or on another backend: the picker
                        // was blank, with no sign of what the chat is set to.
                        if let chosen = conversation.modelOverride, !chosen.isEmpty,
                           !aiManager.allAvailableModelIDs.contains(chosen) {
                            Text("\(chosen) (unavailable)").tag(chosen)
                        }
                        ForEach(aiManager.allAvailableModelIDs, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            } else {
                Text("The active backend (\(globalModelLabel)) doesn't expose selectable models.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack {
                    Text("TEMPERATURE")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .tracking(1.2)
                    Spacer()
                    Text(String(format: "%.2f", tempDraft))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(conversation.temperatureOverride != nil ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary)
                }
                // As far as the setting in Settings goes: a chat couldn't be
                // given a temperature above 1, or keep one it started with.
                Slider(value: $tempDraft, in: 0...2, step: 0.05) { editing in
                    if !editing { conversation.temperatureOverride = tempDraft }
                }
                .accessibilityLabel("Temperature")
                Text("Lower = focused & deterministic · Higher = creative & varied")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }

            Divider()

            HStack {
                Button("Reset to defaults") {
                    conversation.modelOverride = nil
                    conversation.temperatureOverride = nil
                    tempDraft = aiManager.aiParameters.temperature
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(!hasModelParamOverride)
                Spacer()
                Button("Done") { showingModelSettings = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 320)
        .onAppear { tempDraft = conversation.temperatureOverride ?? aiManager.aiParameters.temperature }
    }

    // MARK: - Branch navigator

    private var branchListPopover: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Conversation Branches")
                    .font(AppTheme.Typography.headline)
                Text("Versions saved when you edited or regenerated. Restore one to bring that path back.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(conversation.branches.reversed()) { branch in
                        branchRow(branch)
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 380, height: 380)
    }

    private func branchRow(_ branch: ConversationBranch) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(branch.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                Text("\(branch.messages.count) messages" + (branch.messages.last.map { " · " + MarkdownPlainText.oneLine($0.content.strippingThinkBlocks, limit: 48) } ?? ""))
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Restore") { restoreBranch(branch) }
                .controlSize(.small)
            Button {
                deleteBranch(branch)
            } label: {
                Image(systemName: "trash").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Delete this saved version")
            .accessibilityLabel("Delete saved version")
        }
        .padding(AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        )
    }

    // MARK: - In-conversation Search

    /// IDs of messages containing the search text, in conversation order,
    /// ignoring case and accents. Only what the chat shows is searched: a hit
    /// in a hidden tool turn, or in an attached file's text an older chat
    /// kept in the message, used to count as a match with nothing to show.
    private var searchMatches: [UUID] {
        let query = chatSearchQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return ConversationExport.visibleMessages(conversation.messages)
            .filter { ConversationExport.visibleText(of: $0).localizedStandardContains(query) }
            .map(\.id)
    }

    /// The search text for the message holding the current match, so its
    /// folded files can open to show it; nil for every other message.
    private func revealedText(in messageID: UUID, spotlightID: UUID?) -> String? {
        guard spotlightID == messageID else { return nil }
        return chatSearchQuery.trimmingCharacters(in: .whitespaces)
    }

    private var currentMatchID: UUID? {
        let matches = searchMatches
        guard !matches.isEmpty else { return nil }
        return matches[min(currentMatchIndex, matches.count - 1)]
    }

    private var chatSearchBar: some View {
        // Looked up once: each time goes through the whole chat.
        let matchCount = searchMatches.count
        return HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Colors.textTertiary)

            TextField("Find in conversation…", text: $chatSearchQuery)
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.caption)
                .focused($isChatSearchFocused)
                .onKeyPress(.escape) {
                    closeChatSearch()
                    return .handled
                }
                .onSubmit { stepMatch(1) }
                .onChange(of: chatSearchQuery) { _, _ in
                    currentMatchIndex = 0
                    jumpToCurrentMatch()
                }

            if matchCount > 0 {
                Text("\(min(currentMatchIndex, matchCount - 1) + 1) of \(matchCount)")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .monospacedDigit()
            } else if !chatSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("No matches")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }

            Button { stepMatch(-1) } label: {
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .disabled(matchCount == 0)
            .help("Previous match (⇧⌘G)")
            .accessibilityLabel("Previous match")

            Button { stepMatch(1) } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .disabled(matchCount == 0)
            .help("Next match (↩ or ⌘G)")
            .accessibilityLabel("Next match")

            Button { closeChatSearch() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .help("Close search (Esc)")
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.backgroundSecondary.opacity(0.4))
    }

    private func openChatSearch() {
        guard !conversation.messages.isEmpty else { return }
        withAnimation(AppTheme.Animations.quick) { isChatSearching = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            isChatSearchFocused = true
        }
    }

    /// Opens Find on the words this chat was found by in the sidebar, at
    /// the first place they appear.
    private func startPendingFind() {
        guard let query = PendingChatFind.queries.removeValue(forKey: conversation.id),
              let text = ConversationExport.findText(for: query, in: conversation.messages) else { return }
        isChatSearching = true
        chatSearchQuery = text
        currentMatchIndex = 0
        // Once the chat has laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { jumpToCurrentMatch() }
    }

    private func closeChatSearch() {
        withAnimation(AppTheme.Animations.quick) {
            isChatSearching = false
            chatSearchQuery = ""
            currentMatchIndex = 0
        }
        isInputFocused = true
    }

    /// Cycles to the next/previous match, wrapping at either end.
    private func stepMatch(_ delta: Int) {
        let matches = searchMatches
        guard !matches.isEmpty else { return }
        let bounded = min(currentMatchIndex, matches.count - 1)
        currentMatchIndex = ((bounded + delta) % matches.count + matches.count) % matches.count
        jumpToCurrentMatch()
    }

    private func jumpToCurrentMatch() {
        guard let id = currentMatchID else { return }
        // Without an animation, as in `scrollToBottom`.
        scrollProxy?.scrollTo(id, anchor: .center)
        // Then to the words themselves, once the message is laid out.
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard isChatSearching, currentMatchID == id else { return }
            scrollProxy?.scrollTo(MessageMarkdownView.matchID, anchor: .center)
        }
    }

    // MARK: - Messages Area

    private var messagesArea: some View {
        messagesList
            .background {
                if !showingVoiceMode {
                    AutoReader(generationService: generationService, conversationID: conversation.id,
                               voiceManager: voiceManager, isOn: readsAnswersAloud)
                }
            }
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: AppTheme.Spacing.xl) {
                    // Worked out once, not per message: each lookup filters
                    // the whole conversation.
                    let spotlightID = isChatSearching ? currentMatchID : nil
                    let dayDividers = dayDividerCache.dividers(in: conversation.messages)
                    ForEach(conversation.messages) { message in
                        if let day = dayDividers[message.id] {
                            Text(day)
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                                .frame(maxWidth: .infinity)
                                .accessibilityAddTraits(.isHeader)
                        }
                        MessageBubble(
                            message: message,
                            isStreaming: false,
                            onPlay: { voiceManager.speak(text: message.forModel.content) },
                            onDelete: { deleteMessage(message) },
                            onEdit: editAction(for: message),
                            onRegenerate: message.role == .assistant ? { regenerate(from: message) } : nil,
                            onCompare: message.role == .assistant ? { startComparison(for: message) } : nil,
                            onSelectVariant: message.role == .assistant ? { index in selectVariant(for: message, index: index) } : nil,
                            onContinue: continueAction(for: message),
                            onRetry: retryAction(for: message),
                            onQuote: quoteAction(for: message),
                            onNewChatFromHere: newChatAction(for: message)
                        )
                        .id(message.id)
                        .environment(\.revealedText, revealedText(in: message.id, spotlightID: spotlightID))
                        .background {
                            // Spotlight the active search match.
                            if spotlightID == message.id {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(AppTheme.Colors.accentPrimary.opacity(0.08))
                                    .padding(-6)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if isStreaming {
                        StreamingAnswerView(
                            generationService: generationService,
                            conversationID: conversation.id,
                            voiceManager: voiceManager,
                            isFollowingLatest: isFollowingLatest,
                            proxy: proxy
                        )
                        .id(StreamingAnswerView.scrollID)
                    } else if isUnanswered {
                        AnswerNowRow(action: answerLastQuestion)
                    }
                }
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, AppTheme.Spacing.xl)
                .padding(.vertical, AppTheme.Spacing.lg)
            }
            // A chat opens at its latest message, not its first.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: ChatScrollSpot.self, of: { ChatScrollSpot($0) }) { old, new in
                let follows = ChatScrollSpot.follows(was: isFollowingLatest, from: old, to: new)
                if follows != isFollowingLatest {
                    withAnimation(AppTheme.Animations.quick) { isFollowingLatest = follows }
                }
            }
            .overlay(alignment: .bottom) {
                if !isFollowingLatest {
                    Button {
                        isFollowingLatest = true
                        scrollToBottom(proxy: proxy)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .frame(width: 30, height: 30)
                            .background(.regularMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(AppTheme.Colors.divider))
                    }
                    .buttonStyle(.plain)
                    .help("Jump to the latest message")
                    .accessibilityLabel("Jump to the latest message")
                    .padding(.bottom, AppTheme.Spacing.md)
                    .transition(.opacity)
                }
            }
            .onAppear { scrollProxy = proxy }
            .onChange(of: conversation.messages.count) { _, _ in
                // A message just sent: show it, wherever the chat was.
                if conversation.messages.last?.role == .user { isFollowingLatest = true }
                if isFollowingLatest { scrollToBottom(proxy: proxy) }
            }
        }
    }

    
    // MARK: - Welcome Layout (centered input like ChatGPT/Claude)

    private static let temporaryNote = "This chat won't be saved or remembered. It's gone when you quit LocalMind."

    /// Makes a new chat a temporary one, before anything is sent.
    private var temporaryToggle: some View {
        Button {
            conversation.isTemporary.toggle()
            // Typed before the choice, it's on disk as a draft.
            if conversation.isTemporary {
                draftSaveTask?.cancel()
                clearDraft()
            }
        } label: {
            Label("Temporary", systemImage: "hourglass")
                .font(AppTheme.Typography.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(conversation.isTemporary ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary)
        .help("A chat that isn't saved or remembered (⌥⌘N)")
        .accessibilityLabel("Temporary chat")
        .accessibilityAddTraits(conversation.isTemporary ? .isSelected : [])
    }

    private var welcomeLayout: some View {
        VStack(spacing: 0) {
            if !hasSeenWelcomeHint {
                welcomeHint
            }

            Spacer()

            VStack(spacing: AppTheme.Spacing.xxl) {
                VStack(spacing: AppTheme.Spacing.lg) {
                    Image(systemName: "brain.head.profile")
                        .accessibilityHidden(true)
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(AppTheme.Colors.accentGradient)

                    Text("What can I help you with?")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                }

                inputBar

                // Agent controls for a brand-new chat (the header, which
                // normally hosts these, only appears once messages exist).
                HStack(spacing: AppTheme.Spacing.md) {
                    agentPicker
                    temporaryToggle
                    if !dataStore.agents.isEmpty {
                        Button {
                            showingAgentTeam = true
                        } label: {
                            Label("Ask multiple agents", systemImage: "person.3")
                                .font(AppTheme.Typography.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .help("Send one prompt to several agents in parallel")
                    }
                }

                if conversation.isTemporary {
                    Text(Self.temporaryNote)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
            }

            Spacer()

            // Suggestion chips at the bottom
            VStack(spacing: AppTheme.Spacing.md) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: AppTheme.Spacing.sm) {
                    SuggestionChip(icon: "pencil.and.outline", text: "Help me write an email", color: .blue) {
                        startSuggestion("Help me write a professional email about ")
                    }
                    SuggestionChip(icon: "lightbulb", text: "Brainstorm ideas", color: .orange) {
                        startSuggestion("Help me brainstorm ideas for ")
                    }
                    SuggestionChip(icon: "doc.text.magnifyingglass", text: "Summarize a document", color: .purple) {
                        // The document is what's missing: ask for it first.
                        if pickFile() {
                            startSuggestion("Summarize this.")
                        } else {
                            startSuggestion("Can you summarize this for me: ")
                        }
                    }
                    SuggestionChip(icon: "chevron.left.forwardslash.chevron.right", text: "Help me code", color: .green) {
                        startSuggestion("Help me write code that ")
                    }
                }
                .frame(maxWidth: 600)

                Text("Drop files, a folder, an image or a web link here, or paste them with ⌘V")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(.bottom, AppTheme.Spacing.xl)
        }
        .frame(maxWidth: .infinity)
    }

    /// One-time onboarding banner — dismisses for good once seen. Points the
    /// user at the ? button rather than forcing a modal tour.
    private var welcomeHint: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "hand.wave")
                .accessibilityHidden(true)
                .foregroundStyle(AppTheme.Colors.accentPrimary)

            Text("Welcome! Press ⌘N for a new chat, drop a file to analyze it, or click ? in the sidebar for shortcuts.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: AppTheme.Spacing.md)

            Button {
                withAnimation(AppTheme.Animations.quick) { hasSeenWelcomeHint = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                .fill(AppTheme.Colors.accentPrimary.opacity(0.08))
        }
        .frame(maxWidth: 600)
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.top, AppTheme.Spacing.lg)
    }

    // MARK: - Input Bar

    // One-time ask, earned: only after ten real conversations, dismissible
    // forever with one click either way. Stars are the social proof that
    // brings the next user in.
    @AppStorage("didPromptForGitHubStar") private var didPromptForGitHubStar = false

    @ViewBuilder
    private var starPromptBanner: some View {
        if !didPromptForGitHubStar && dataStore.conversations.count >= 10 {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("⭐")
                Text("Enjoying LocalMind? A star on GitHub helps others find it.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                Spacer()
                Button("Star it") {
                    didPromptForGitHubStar = true
                    if let url = URL(string: "https://github.com/Dizzy918/LocalMind") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                Button("No thanks") {
                    didPromptForGitHubStar = true
                }
                .controlSize(.small)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(AppTheme.Colors.backgroundSecondary)
            )
            .padding(.bottom, AppTheme.Spacing.sm)
        }
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
            starPromptBanner
            VStack(spacing: 0) {
                // "/" and part of a saved prompt's name: the prompts that
                // match, and Return takes the first.
                if !slashSuggestions.isEmpty {
                    slashSuggestionList
                }
                if let notice = aiManager.cloudNotice(for: chatModel) {
                    Label(notice, systemImage: "cloud")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.top, AppTheme.Spacing.md)
                }
                // Attachment preview inside the pill
                if let name = readingAttachmentName {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Reading \(name)…")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.md)
                }
                if isProcessingImage {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Optimizing image...")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.md)
                }
                WaitingMessageRow(
                    generationService: generationService, conversationID: conversation.id, takeBack: takeBack
                )
                if !attachedImages.isEmpty { attachedPictures }
                if !pendingAttachments.isEmpty {
                    attachmentChips
                }

                // Text field row
                HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                    // Left action buttons
                    HStack(spacing: 2) {
                        HoverIconButton(
                            systemName: "paperclip",
                            size: 16,
                            helpText: "Attach files or a folder",
                            action: { pickFile() }
                        )

                        HoverIconButton(
                            systemName: "book",
                            size: 16,
                            helpText: "Prompt library",
                            action: { showingSnippets = true }
                        )
                        .popover(isPresented: $showingSnippets, arrowEdge: .top) {
                            snippetPopover
                        }

                        HStack(spacing: 2) {
                            HoverIconButton(
                                systemName: voiceManager.isRecording ? "mic.fill" : "mic",
                                size: 16,
                                baseColor: voiceManager.isRecording ? .red : AppTheme.Colors.textTertiary,
                                hoverColor: voiceManager.isRecording ? .red : AppTheme.Colors.textPrimary,
                                helpText: voiceManager.isRecording ? "Stop" : "Dictate",
                                action: {
                                    if !voiceManager.isRecording {
                                        preDictationText = inputText
                                        dictatedInput = inputText
                                        isDictating = true
                                    }
                                    voiceManager.toggleRecording()
                                }
                            )

                            if voiceManager.isRecording {
                                AudioLevelIndicator(level: voiceManager.audioLevel)
                                    .transition(.opacity)
                            }
                        }
                        .animation(AppTheme.Animations.quick, value: voiceManager.isRecording)

                        // Once an answer was being read aloud, nothing here
                        // could stop it.
                        if voiceManager.isSpeaking {
                            HoverIconButton(
                                systemName: "speaker.slash.fill",
                                size: 16,
                                baseColor: AppTheme.Colors.accentPrimary,
                                helpText: "Stop reading aloud",
                                action: { voiceManager.stopSpeaking() }
                            )
                        }
                    }

                    // Text input
                    ZStack(alignment: .topLeading) {
                        if isDictating && voiceManager.isRecording {
                            let prefix = preDictationText.trimmingCharacters(in: .whitespaces)
                            let space = prefix.isEmpty || voiceManager.transcribedText.isEmpty ? "" : " "
                            Text(dictationAttributedString(prefix: prefix, space: space, dictated: voiceManager.transcribedText))
                                .font(MessageMarkdownView.bodyFont(textSize))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        TextField("Message LocalMind...", text: $inputText, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(MessageMarkdownView.bodyFont(textSize))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1...8)
                            .opacity(isDictating && voiceManager.isRecording ? 0 : 1)
                            .focused($isInputFocused)
                            // The placeholder is its name only while it's empty.
                            .accessibilityLabel("Message")
                            // Esc in the message box stops an answer coming in,
                            // or being read aloud.
                            .onKeyPress(.escape) {
                                if isStreaming {
                                    stopStreaming()
                                } else if voiceManager.isSpeaking {
                                    voiceManager.stopSpeaking()
                                } else {
                                    return .ignored
                                }
                                return .handled
                            }
                    }
                    .onChange(of: voiceManager.transcribedText) { _, newText in
                        guard isDictating, voiceManager.isRecording || inputText == dictatedInput else { return }
                        let prefix = preDictationText.trimmingCharacters(in: .whitespaces)
                        inputText = prefix.isEmpty ? newText : (newText.isEmpty ? prefix : prefix + " " + newText)
                        dictatedInput = inputText
                    }
                    .onSubmit {
                        let offered = slashSuggestions
                        if !offered.isEmpty {
                            takeSlashSuggestion(offered[min(slashChoice, offered.count - 1)])
                        } else if canSend || canSendNext {
                            sendMessage()
                        }
                    }

                    if canSendNext { SendNextButton(action: sendMessage) }

                    // Send button — icon must contrast with accentPrimary which
                    // is white in dark mode and black in light mode.
                    Button {
                        if isStreaming { stopStreaming() } else { sendMessage() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(canSend || isStreaming ? AppTheme.Colors.accentPrimary : AppTheme.Colors.backgroundTertiary)
                            Image(systemName: isStreaming ? "stop.fill" : "arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(
                                    canSend || isStreaming
                                        ? AppTheme.Colors.backgroundPrimary
                                        : AppTheme.Colors.textTertiary
                                )
                        }
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help(isStreaming ? "Stop (Esc)" : "Send (⌘↩)")
                    .accessibilityLabel(isStreaming ? "Stop" : "Send")
                    .disabled(!canSend && !isStreaming)
                    // With a message typed, ⌘Return sends it next.
                    .keyboardShortcut(canSendNext ? nil : KeyboardShortcut(.return, modifiers: .command))
                    .symbolEffect(.bounce, value: isStreaming)
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.sm)
            }
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusXL)
                    .fill(AppTheme.Colors.backgroundSecondary)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusXL)
                            .stroke(AppTheme.Colors.border, lineWidth: 1)
                    }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.vertical, AppTheme.Spacing.md)
        }
        .frame(maxWidth: .infinity)
        .background(AppTheme.Colors.backgroundPrimary)
    }
    
    // MARK: - Prompt Library

    /// Saved prompts, one click from any chat. The current draft can be
    /// captured as a new snippet without leaving the popover.
    private var snippetPopover: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Prompt Library")
                .font(AppTheme.Typography.headline)

            if dataStore.promptSnippets.isEmpty {
                Text("Save prompts you reuse — they'll be one click away in any chat, or type / and part of a name in the message box.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(dataStore.promptSnippets) { snippet in
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Button {
                                    insertSnippet(snippet)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(snippet.title)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(AppTheme.Colors.textPrimary)
                                            .lineLimit(1)
                                        Text(snippet.text)
                                            .font(AppTheme.Typography.captionSecondary)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(snippet.text)

                                Button {
                                    snippetPendingDeletion = snippet
                                } label: {
                                    Image(systemName: "trash").font(.system(size: 10))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Delete snippet")
                                .accessibilityLabel("Delete snippet")
                            }
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                            )
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            Divider()

            if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Type something in the message box to save it here.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            } else {
                HStack(spacing: AppTheme.Spacing.sm) {
                    TextField("Title (optional)", text: $newSnippetTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Save draft") {
                        let trimmedTitle = newSnippetTitle.trimmingCharacters(in: .whitespaces)
                        let fallback = String(inputText.prefix(30)) + (inputText.count > 30 ? "…" : "")
                        dataStore.savePromptSnippet(PromptSnippet(
                            title: trimmedTitle.isEmpty ? fallback : trimmedTitle,
                            text: inputText
                        ))
                        newSnippetTitle = ""
                    }
                    .controlSize(.small)
                }
                Text("Saves what's currently typed in the message box.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 320)
        .confirmationDialog(
            "Delete the saved prompt “\(snippetPendingDeletion?.title ?? "")”?",
            isPresented: Binding(
                get: { snippetPendingDeletion != nil },
                set: { if !$0 { snippetPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: snippetPendingDeletion
        ) { snippet in
            Button("Delete", role: .destructive) {
                dataStore.deletePromptSnippet(snippet)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The saved prompts offered for a "/" typed in the message box.
    private var slashSuggestions: [PromptSnippet] {
        PromptSnippet.matching(slashCommand: inputText, in: dataStore.promptSnippets)
    }

    /// ↑ and ↓ choose; only the first could be taken without the mouse.
    private var slashSuggestionList: some View {
        let chosen = min(slashChoice, slashSuggestions.count - 1)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(slashSuggestions.enumerated()), id: \.element.id) { index, snippet in
                Button {
                    takeSlashSuggestion(snippet)
                } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: "book")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                        Text(snippet.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1)
                        Text(snippet.text)
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if index == chosen {
                            Text("↩")
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(index == chosen ? AppTheme.Colors.accentPrimary.opacity(0.1) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(snippet.text)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.top, AppTheme.Spacing.sm)
    }

    /// The "/" and name typed are replaced by the prompt.
    private func takeSlashSuggestion(_ snippet: PromptSnippet) {
        inputText = ""
        insertSnippet(snippet)
    }

    private func insertSnippet(_ snippet: PromptSnippet) {
        let expanded = PromptSnippet.expandVariables(
            in: snippet.text,
            clipboard: NSPasteboard.general.string(forType: .string)
        )
        if inputText.isEmpty {
            inputText = expanded
        } else {
            inputText += (inputText.hasSuffix(" ") || inputText.hasSuffix("\n") ? "" : " ") + expanded
        }
        showingSnippets = false
        isInputFocused = true
    }

    // MARK: - Actions

    /// Whether the model this conversation will use looks able to read
    /// images. Only a hint: it used to block sending unless the model's name
    /// contained "llava", which shut out gemma3, qwen2.5vl, llama3.2-vision
    /// and every other vision model. The server has the final word.
    private var isVisionCompatible: Bool {
        // The model this conversation will actually use: its own pin, then
        // its agent's, then the global selection.
        aiManager.supportsVision(model: chatModel)
    }

    /// The model this chat asks for: its own, then its agent's. nil for the
    /// one selected.
    private var chatModel: String? {
        conversation.modelOverride ?? currentAgent?.modelID
    }
    
    private var canSend: Bool {
        hasSomethingToSend && !isStreaming && aiManager.currentService != nil
    }

    /// Something typed while an answer is being written.
    private var canSendNext: Bool { isStreaming && hasSomethingToSend }

    private var hasSomethingToSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachedImages.isEmpty || !pendingAttachments.isEmpty
    }

    /// A message that was waiting, back in the message box above whatever is
    /// there by now.
    private func takeBack(_ message: ChatMessage) {
        let parts = ComposerAttachment.split(message.content)
        let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        inputText = [parts.text, typed].filter { !$0.isEmpty }.joined(separator: "\n\n")
        pendingAttachments = parts.attachments + pendingAttachments
        attachedImages = Array((message.images + attachedImages).prefix(ChatMessage.maximumImages))
        isInputFocused = true
    }
    
    private func sendMessage() {
        guard canSend || canSendNext else { return }
        
        // Stop dictation gracefully if user sends while still speaking
        voiceManager.stopRecording()
        // Nor is the last answer read on over the next question.
        if !isStreaming { voiceManager.stopSpeaking() }
        
        let content = ComposerAttachment.message(text: inputText, attachments: pendingAttachments)
        let finalContent = content.isEmpty && !attachedImages.isEmpty
            ? "Please describe \(attachedImages.count == 1 ? "this image" : "these images")." : content
        
        var userMessage = ChatMessage(role: .user, content: finalContent)
        userMessage.images = attachedImages
        let goesNext = isStreaming
        if goesNext {
            generationService.sendNext(userMessage, in: conversation.id)
        } else {
            conversation.messages.append(userMessage)
            conversation.updateTitleIfNeeded()
            conversation.updatedAt = Date()
            // Picked up again: back in the list, under Today.
            conversation.isArchived = false
        }

        inputText = ""
        attachedImages = []
        hasTooManyPictures = false
        pendingAttachments = []
        historyOffset = 0
        clearDraft()
        if goesNext { return }

        dataStore.saveConversation(conversation)

        let isFirstMessage = conversation.messages.filter({ $0.role == .user }).count == 1
        generationService.start(conversationID: conversation.id)

        // Name the chat once the first answer is in. Sent first, the title
        // and emoji requests queued ahead of the answer on servers that run
        // one request at a time (Ollama's default), so the first reply waited
        // for two extra generations — long ones with a reasoning model.
        if isFirstMessage {
            // The message box moves from the middle to the bottom, which is
            // another field to SwiftUI: what was typed next went nowhere
            // until it was clicked.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                isInputFocused = true
            }
            let conversationID = conversation.id
            Task {
                await generationService.waitUntilFinished(conversationID)
                generateEmojiIfNeeded()
                generateTitleIfNeeded()
            }
        }
    }
    
    /// A failed answer at the end of the chat can be asked for again in a click.
    private func retryAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.isFailureNotice, message.id == conversation.messages.last?.id, !isStreaming else { return nil }
        return { regenerate(from: message) }
    }

    /// Continue is offered on the last answer, when it was cut off and the
    /// chat can send.
    private func continueAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.stoppedAtLengthLimit == true || message.wasStopped,
              message.id == conversation.messages.last?.id,
              !isStreaming, aiManager.currentService != nil else { return nil }
        return { continueAnswer() }
    }

    /// Asks for the rest of an answer that stopped at the length limit, as
    /// the user would by typing it.
    private func continueAnswer() {
        guard !isStreaming, aiManager.currentService != nil else { return }
        conversation.messages.append(ChatMessage(
            role: .user,
            content: "Continue exactly where you stopped, without repeating what you already wrote."
        ))
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
    }

    /// The title in a model's reply, or nil if there isn't a usable one.
    /// A reasoning model's reply starts with its thinking, whose first line
    /// ("<think>") used to become the chat's title.
    nonisolated static func cleanedTitle(from response: String) -> String? {
        var title = response.strippingThinkBlocks
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        for prefix in ["Title: ", "title: ", "Title - ", "**Title:** "] where title.hasPrefix(prefix) {
            title = String(title.dropFirst(prefix.count))
        }
        // Quotes and markdown emphasis the prompt asked the model to leave
        // out, around the title or inside it ("Planning a **Kyoto** Trip").
        title = MarkdownPlainText.inline(title)
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’*_#`").union(.whitespaces))
        if title.hasSuffix(".") { title.removeLast() }
        guard !title.isEmpty, title.count <= 60 else { return nil }
        return title
    }

    /// Asks the AI to generate a title for the conversation
    private func generateTitleIfNeeded() {
        guard let firstMessage = conversation.messages.first(where: { $0.role == .user }),
              let service = aiManager.currentService else { return }
        // A name the user gave the chat (renamed before or while it was
        // answered) stays; only the stand-in title is replaced.
        let titleAtStart = conversation.title
        let conversationID = conversation.id
        let model = aiManager.housekeepingModel(for: conversation)
        guard Conversation.isStandInTitle(titleAtStart, firstMessage: firstMessage.content) else { return }

        Task { @MainActor in
            // The question, then the start of any attached file: a message
            // opens with its files, and the title is about the question.
            let truncated = ChatGenerationService.retrievalQuery(from: firstMessage.content, limit: 300)
            let prompt = """
            Generate a short, specific title (3-6 words) for a conversation that starts with this message:

            "\(truncated)"

            Rules:
            - Be specific to the topic, not generic (e.g. "Python Sorting Algorithm Help" not "Coding Question")
            - Use title case
            - No quotes, no punctuation at the end, no preamble
            - If the message asks about a specific thing, name that thing
            - Reply with ONLY the title
            """

            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            do {
                let response = try await service.generateOnce(
                    prompt: prompt,
                    systemPrompt: "You are a concise title generator. Output only the title, nothing else. No quotes, no explanation.",
                    modelOverride: model,
                    parameters: aiManager.parameters(temperature: 0.3),
                    tools: nil
                )

                let title = Self.cleanedTitle(from: response)
                    ?? Conversation.provisionalTitle(from: firstMessage.content)
                    ?? titleAtStart
                updateStored(conversationID) { if $0.title == titleAtStart { $0.title = title } }
            } catch {
                guard let fallback = Conversation.provisionalTitle(from: firstMessage.content) else { return }
                updateStored(conversationID) { if $0.title == titleAtStart { $0.title = fallback } }
            }
        }
    }
    
    /// Changes the stored chat, if it's still there. The name and the emoji
    /// arrive seconds after they were asked for: with the chat deleted
    /// meanwhile, saving them put an empty "New Conversation" in the sidebar.
    private func updateStored(_ id: UUID, _ change: (inout Conversation) -> Void) {
        guard var stored = dataStore.conversations.first(where: { $0.id == id }) else { return }
        change(&stored)
        dataStore.saveConversation(stored)
    }

    /// Asks the AI to pick a relevant emoji for the conversation topic
    private func generateEmojiIfNeeded() {
        guard conversation.emoji == nil,
              let firstMessage = conversation.messages.first(where: { $0.role == .user }),
              let service = aiManager.currentService else { return }
        let conversationID = conversation.id
        let fallback = conversation.toolType.emoji
        let model = aiManager.housekeepingModel(for: conversation)

        Task { @MainActor in
            // The topic is in the opening lines; a pasted document needn't be
            // sent again in full just to pick an icon.
            let prompt = """
            Pick ONE emoji that best represents this topic: "\(ChatGenerationService.retrievalQuery(from: firstMessage.content, limit: 300))"
            Reply with EXACTLY one emoji character. Nothing else.
            """
            
            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            do {
                let response = try await service.generateOnce(
                    prompt: prompt,
                    systemPrompt: "You output exactly one emoji. No words, no punctuation, just one emoji.",
                    modelOverride: model,
                    parameters: aiManager.parameters(temperature: 0.3),
                    tools: nil
                )
                
                // Extract the first emoji from the answer — not from a
                // reasoning model's thinking, which can mention several.
                let emoji = extractFirstEmoji(from: response.strippingThinkBlocks).map { String($0) } ?? fallback
                updateStored(conversationID) { $0.emoji = emoji }
            } catch {
                updateStored(conversationID) { $0.emoji = fallback }
            }
        }
    }
    
    /// Scans a string and returns the first emoji character found
    private func extractFirstEmoji(from string: String) -> Character? {
        for char in string {
            if char.unicodeScalars.first?.properties.isEmoji == true && char.unicodeScalars.first?.value ?? 0 > 0x23F {
                return char
            }
        }
        return nil
    }
    
    // MARK: - Message Actions

    /// Delete a single message from the conversation.
    private func deleteMessage(_ message: ChatMessage) {
        guard let index = conversation.messages.firstIndex(where: { $0.id == message.id }) else { return }
        conversation.messages.remove(at: index)
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)

        // Edit → Undo Delete Message puts it back where it was.
        let conversationID = conversation.id
        undoManager?.registerUndo(withTarget: dataStore) { store in
            MainActor.assumeIsolated {
                guard var restored = store.conversations.first(where: { $0.id == conversationID }),
                      !restored.messages.contains(where: { $0.id == message.id }) else { return }
                restored.messages.insert(message, at: min(index, restored.messages.count))
                store.saveConversation(restored)
            }
        }
        undoManager?.setActionName("Delete Message")
    }

    /// Editing a question asks it again. Editing an answer keeps the change
    /// as a new version of it, which what's asked next builds on.
    private func editAction(for message: ChatMessage) -> ((String) -> Void)? {
        switch message.role {
        // The field edited in is gone with the edit, and what was typed next
        // with it: back to the message box.
        case .user:
            return { editAndResend(message: message, newContent: $0); isInputFocused = true }
        case .assistant where !message.isFailureNotice:
            return { saveEditedAnswer(message, as: $0); isInputFocused = true }
        default:
            return nil
        }
    }

    private func saveEditedAnswer(_ message: ChatMessage, as edited: String) {
        guard let index = conversation.messages.firstIndex(where: { $0.id == message.id }) else { return }
        let current = conversation.messages[index]
        guard let updated = current.editedAnswer(edited) else { return }
        conversation.messages[index] = updated
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
    }

    /// Replace a user message's content and regenerate the AI response from that point.
    /// Drops everything after the edited message, then asks the AI to respond again.
    private func editAndResend(message: ChatMessage, newContent: String) {
        guard let index = conversation.messages.firstIndex(where: { $0.id == message.id }) else { return }

        // Stop any in-flight stream first
        if isStreaming { stopStreaming() }

        // Preserve the path we're about to fork away from.
        snapshotBranch(divergingAt: index, label: "Before edit")

        // Truncate to and including the edited message, with updated content
        var updatedMessage = conversation.messages[index]
        updatedMessage.content = newContent
        conversation.messages = Array(conversation.messages[..<index]) + [updatedMessage]
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)

        generationService.start(conversationID: conversation.id)
    }

    /// Regenerate an AI response: remove the AI message (and anything after it) and re-prompt.
    private func regenerate(from message: ChatMessage) {
        guard let index = conversation.messages.firstIndex(where: { $0.id == message.id }) else { return }

        if isStreaming { stopStreaming() }

        var carryVariants: [AnswerVersion]?
        if index == conversation.messages.count - 1 {
            // Re-rolling the latest answer: keep the existing answer(s) as
            // switchable variants of this turn (the ‹ i/n › navigator).
            carryVariants = message.versionsToKeep
            conversation.messages = Array(conversation.messages[..<index])
        } else {
            // Mid-conversation: the tail below would be invalidated, so snapshot
            // the whole path and truncate instead of making per-turn variants.
            snapshotBranch(divergingAt: index, label: "Before regenerate")
            conversation.messages = Array(conversation.messages[..<index])
        }
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)

        generationService.start(conversationID: conversation.id, carryVariants: carryVariants)
    }

    /// ⌘R: another try at the answer the chat ends with.
    private func regenerateLastAnswer() {
        guard !isStreaming, let last = conversation.messages.last else { return }
        if last.role == .assistant { regenerate(from: last) } else { answerLastQuestion() }
    }

    /// The chat ends with a question: its answer was stopped before the first
    /// word, or LocalMind quit during it. Asking again meant typing it again.
    private var isUnanswered: Bool {
        !isStreaming && conversation.messages.last?.role == .user && aiManager.currentService != nil
    }

    private func answerLastQuestion() {
        guard isUnanswered else { return }
        dataStore.saveConversation(conversation)
        generationService.start(conversationID: conversation.id)
    }

    /// ⇧⌘C: the latest answer as it reads, on the clipboard.
    private func copyLastAnswer() {
        guard let answer = conversation.messages.last(where: { $0.role == .assistant && !$0.isFailureNotice }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ConversationExport.copiedText(of: answer), forType: .string)
    }

    /// Switch which stored variant of an assistant turn is displayed.
    private func selectVariant(for message: ChatMessage, index: Int) {
        guard let i = conversation.messages.firstIndex(where: { $0.id == message.id }),
              conversation.messages[i].variants?.indices.contains(index) == true else { return }
        conversation.messages[i].showVersion(at: index)
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)
    }

    // MARK: - Branches

    /// Save the current message list as a recoverable branch before a fork
    /// (edit or regenerate) discards part of it. No-op when nothing is lost.
    private func snapshotBranch(divergingAt index: Int, label: String) {
        guard index < conversation.messages.count else { return }
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        conversation.branches.append(ConversationBranch(label: "\(label) · \(stamp)", messages: conversation.messages))
        // Keep only the most recent few so a long editing session can't bloat
        // the on-disk conversation.
        if conversation.branches.count > 10 {
            conversation.branches.removeFirst(conversation.branches.count - 10)
        }
    }

    /// Load a saved branch, first stashing the current path so the switch is
    /// itself reversible.
    private func restoreBranch(_ branch: ConversationBranch) {
        if isStreaming { stopStreaming() }
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        let currentMessages = conversation.messages
        conversation.branches.removeAll { $0.id == branch.id }
        conversation.branches.append(ConversationBranch(label: "Replaced · \(stamp)", messages: currentMessages))
        if conversation.branches.count > 10 {
            conversation.branches.removeFirst(conversation.branches.count - 10)
        }
        conversation.messages = branch.messages
        conversation.updatedAt = Date()
        showingBranches = false
    }

    private func deleteBranch(_ branch: ConversationBranch) {
        conversation.branches.removeAll { $0.id == branch.id }
    }

    /// A ⚠️ notice isn't something to answer.
    private func quoteAction(for message: ChatMessage) -> (() -> Void)? {
        guard !message.isFailureNotice else { return nil }
        return { quoteInReply(message) }
    }

    /// The message, quoted, above whatever is already in the message box.
    private func quoteInReply(_ message: ChatMessage) {
        let quote = ConversationExport.quote(of: message)
        guard !quote.isEmpty else { return }
        let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        inputText = quote + "\n\n" + typed
        isInputFocused = true
    }

    private func newChatAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.role == .assistant else { return nil }
        return { newChat(from: message) }
    }

    /// A new chat with this one's messages up to and including `message`,
    /// opened in its place, to take the conversation another way from there.
    private func newChat(from message: ChatMessage) {
        let copy = dataStore.duplicateConversation(conversation, through: message.id)
        NotificationCenter.default.post(name: .openConversation, object: copy.id)
    }

    /// Opens the side-by-side compare sheet for an assistant message, capturing
    /// the same prior context that produced it so a different model answers the
    /// identical prompt. The result is non-destructive until the user chooses.
    private func startComparison(for message: ChatMessage) {
        guard let index = conversation.messages.firstIndex(where: { $0.id == message.id }) else { return }
        // The chat as it was when the answer was asked for.
        var upToQuestion = conversation
        upToQuestion.messages = Array(conversation.messages[..<index])
        if upToQuestion.summarizedMessageCount > index { upToQuestion.contextSummary = nil }
        // The agent that wrote it, which auto-routing may have picked.
        let agent = message.agentName.flatMap { name in dataStore.agents.first { $0.name == name } } ?? currentAgent
        comparison = ModelComparisonRequest(
            messageID: message.id,
            conversation: upToQuestion,
            agent: agent,
            originalContent: message.content,
            answeredBy: message.modelUsed
        )
    }

    private func stopStreaming() {
        voiceManager.stopSpeaking()
        generationService.stop(conversationID: conversation.id)
    }
    
    /// Goes there in one step. Animated, the scroll could chase its own tail:
    /// the list only guesses the height of messages it hasn't drawn, and from
    /// further up the chat each frame of the animation changed the guess, back
    /// and forth, with the app frozen until it was force-quit.
    private func scrollToBottom(proxy: ScrollViewProxy) {
        if isStreaming {
            proxy.scrollTo(StreamingAnswerView.scrollID, anchor: .bottom)
        } else if let lastMessage = conversation.messages.last {
            proxy.scrollTo(lastMessage.id, anchor: .bottom)
        }
    }
    
    /// ↑/↓ cycle through previously sent prompts — but only from the message
    /// box, and only while it's empty or still showing a recalled prompt.
    /// Otherwise the key does what it normally does: these shortcuts used to
    /// fire everywhere in the chat, so ↑ in a multi-line draft replaced the
    /// whole draft with the last prompt instead of moving the cursor up.
    private func navigateHistory(up: Bool) {
        let offered = slashSuggestions
        if isInputFocused, !offered.isEmpty {
            slashChoice = min(max(min(slashChoice, offered.count - 1) + (up ? -1 : 1), 0), offered.count - 1)
            return
        }
        let userMessages = conversation.messages.filter { $0.role == .user }
        let showingRecalled = historyOffset > 0
            && historyOffset <= userMessages.count
            && ComposerAttachment.message(text: inputText, attachments: pendingAttachments)
                == userMessages[userMessages.count - historyOffset].content
            && attachedImages == userMessages[userMessages.count - historyOffset].images
        // Files waiting as chips count as a draft: recalling would drop them.
        let isEmpty = inputText.isEmpty && pendingAttachments.isEmpty && attachedImages.isEmpty
        guard isInputFocused, !userMessages.isEmpty, isEmpty || showingRecalled else {
            #if os(macOS)
            let movement = up ? #selector(NSResponder.moveUp(_:)) : #selector(NSResponder.moveDown(_:))
            NSApp.sendAction(movement, to: nil, from: nil)
            #endif
            return
        }
        // Cleared by hand: start again from the most recent prompt.
        if !showingRecalled { historyOffset = 0 }

        if up {
            if historyOffset < userMessages.count {
                historyOffset += 1
                recall(userMessages[userMessages.count - historyOffset])
            }
        } else {
            if historyOffset > 1 {
                historyOffset -= 1
                recall(userMessages[userMessages.count - historyOffset])
            } else if historyOffset == 1 {
                historyOffset = 0
                inputText = ""
                pendingAttachments = []
                attachedImages = []
            }
        }
    }

    /// A sent prompt back in the message box, its files back as chips.
    /// With its pictures: sent again without them, "what's this?" was asked
    /// about nothing.
    private func recall(_ message: ChatMessage) {
        let parts = ComposerAttachment.split(message.content)
        attachedImages = message.images
        hasTooManyPictures = false
        inputText = parts.text
        pendingAttachments = parts.attachments
    }
    
    /// ⌘V. Files copied in Finder are attached as if dropped, and a bare
    /// image (a screenshot, Copy Image) is attached for vision; anything
    /// with text is pasted normally, into whichever field has focus.
    ///
    /// Text used to be appended to the end of the message, wherever the
    /// cursor was and even when the find bar or a message being edited had
    /// focus; and a file copied in Finder attached its icon.
    private func pasteImageFromClipboard() {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            for url in files { attachFile(at: url) }
        } else if pasteboard.string(forType: .string) == nil,
                  let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
                  !images.isEmpty {
            isProcessingImage = true
            Task { @MainActor in
                images.forEach(attachPicture)
                self.isProcessingImage = false
            }
        } else if isInputFocused, let string = pasteboard.string(forType: .string),
                  string.count >= ComposerAttachment.pasteThreshold {
            pendingAttachments.append(ComposerAttachment(name: ComposerAttachment.pastedTextName, fullText: string))
        } else if !NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil),
                  let string = pasteboard.string(forType: .string) {
            // No text field has focus: the message box is the obvious target.
            inputText += string
        }
        #endif
    }
    
    // MARK: - Export

    /// The raw values are what File → Export As sends.
    enum ExportFormat: String {
        case markdown, json, plainText, html, pdf

        var fileExtension: String {
            switch self {
            case .markdown: return "md"
            case .json: return "json"
            case .plainText: return "txt"
            case .html: return "html"
            case .pdf: return "pdf"
            }
        }

        var utType: UTType {
            switch self {
            case .markdown: return .text
            case .json: return .json
            case .plainText: return .plainText
            case .html: return .html
            case .pdf: return .pdf
            }
        }
    }

    private func exportChat(as format: ExportFormat) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [format.utType]
        savePanel.nameFieldStringValue = "\(ConversationExport.fileName(for: conversation.title)).\(format.fileExtension)"

        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            if format == .pdf {
                self.exportPDF(to: url)
            } else {
                let content: String
                switch format {
                case .markdown: content = self.renderMarkdown()
                case .json: content = self.renderJSON()
                case .plainText: content = self.renderPlainText()
                case .html: content = self.renderHTML()
                case .pdf: return
                }
                do {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    ChatExportFailure.show(error)
                }
            }
        }
    }

    private func exportPDF(to url: URL) {
        PDFExportCoordinator.export(html: renderHTML(), to: url)
    }

    private func printChat() {
        guard !conversation.messages.isEmpty else {
            NSSound.beep()
            return
        }
        PDFExportCoordinator.printChat(html: renderHTML(), title: conversation.title)
    }

    private func renderMarkdown() -> String {
        ConversationExport.markdown(title: conversation.title, messages: conversation.messages)
    }

    private func renderPlainText() -> String {
        ConversationExport.plainText(title: conversation.title, messages: conversation.messages)
    }

    private func renderJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(conversation),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    private func renderHTML() -> String {
        let escapedTitle = conversation.title.htmlEscaped
        let body = ConversationExport.htmlBody(messages: conversation.messages)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(escapedTitle)</title>
          <style>
            /* Force light, print-friendly styling regardless of the renderer's
               color scheme so exported PDFs are readable on paper. */
            :root { color-scheme: light; }
            body { font-family: -apple-system, system-ui, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 20px; background: #ffffff; color: #1d1d1f; line-height: 1.6; }
            h1 { font-weight: 600; color: #000; }
            .message { margin: 24px 0; page-break-inside: avoid; }
            .role { font-size: 13px; font-weight: 600; color: #6e6e73; margin-bottom: 4px; }
            .user .content { background: #f0f3f9; padding: 12px 16px; border-radius: 12px; color: #1d1d1f; }
            .assistant .content { padding: 4px 0; color: #1d1d1f; }
            .content p { margin: 0 0 10px; }
            .content > :last-child { margin-bottom: 0; }
            h2, h3, h4, h5, h6 { margin: 16px 0 8px; line-height: 1.3; }
            code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
            p code, .item code, td code, blockquote code { background: #f0f0f2; padding: 1px 4px; border-radius: 4px; }
            pre { background: #f5f5f7; padding: 12px 14px; border-radius: 8px; white-space: pre-wrap; word-wrap: break-word; margin: 0 0 10px; }
            .hl-k { color: #9b2393; }
            .hl-s { color: #c41a16; }
            .hl-c { color: #6e6e73; }
            .hl-n { color: #1c00cf; }
            .hl-a { color: #1a7f37; }
            .hl-r { color: #c41a16; }
            table { border-collapse: collapse; margin: 0 0 10px; }
            th, td { border: 1px solid #d2d2d7; padding: 6px 10px; vertical-align: top; }
            th { background: #f5f5f7; }
            blockquote { margin: 0 0 10px; padding-left: 12px; border-left: 3px solid #d2d2d7; color: #515154; }
            .list { margin: 0 0 10px; }
            .item { display: flex; gap: 6px; margin: 2px 0; }
            .marker { flex: none; min-width: 1em; color: #6e6e73; }
            hr { border: none; border-top: 1px solid #d2d2d7; margin: 12px 0; }
            img { max-width: 100%; max-height: 900px; }
            .user img { max-width: 320px; border-radius: 8px; }
            .attachment { font-size: 13px; color: #515154; }
            .sources { font-size: 12px; color: #6e6e73; }
            @media print {
              body { margin: 0; padding: 24px; }
              .message { page-break-inside: avoid; }
            }
          </style>
        </head>
        <body>
          <h1>\(escapedTitle)</h1>
          \(body)
        </body>
        </html>
        """
    }
    

    // MARK: - Draft Recovery

    private func restoreDraft() {
        let key = DataStore.draftKey(for: conversation.id)
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            inputText = saved
        }
        if let data = UserDefaults.standard.data(forKey: DataStore.draftAttachmentsKey(for: conversation.id)),
           let saved = try? JSONDecoder().decode([ComposerAttachment].self, from: data) {
            pendingAttachments = saved
        }
        switch UserDefaults.standard.object(forKey: DataStore.draftImageKey(for: conversation.id)) {
        case let pictures as [Data]: attachedImages = pictures
        case let picture as Data: attachedImages = [picture] // saved when there could be one
        default: break
        }
    }

    /// The typed text saved at once rather than after the pause in typing:
    /// switching chats or quitting within it used to lose the last words.
    private func saveDraftNow() {
        draftSaveTask?.cancel()
        // A deleted chat's draft went with it.
        guard !conversation.isTemporary, conversation.messages.isEmpty
                || dataStore.conversations.contains(where: { $0.id == conversation.id }) else { return }
        let key = DataStore.draftKey(for: conversation.id)
        if inputText.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(inputText, forKey: key)
        }
    }

    private func clearDraft() {
        UserDefaults.standard.removeObject(forKey: DataStore.draftKey(for: conversation.id))
        UserDefaults.standard.removeObject(forKey: DataStore.draftAttachmentsKey(for: conversation.id))
        UserDefaults.standard.removeObject(forKey: DataStore.draftImageKey(for: conversation.id))
    }

    /// Files waiting to go with the next message, each removable.
    private var attachmentChips: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(pendingAttachments) { attachment in
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "doc.text")
                        .accessibilityHidden(true)
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    Text(attachment.name)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(attachment.sizeLabel)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        pendingAttachments.removeAll { $0.id == attachment.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove \(attachment.name)")
                    .accessibilityLabel("Remove \(attachment.name)")
                }
                .contextMenu {
                    if attachment.source != nil {
                        Button("Add to Knowledge Base Instead") { addToKnowledgeBase(attachment) }
                    }
                    Button("Put in Message Box") { moveToMessageBox(attachment) }
                    Button("Remove", role: .destructive) {
                        pendingAttachments.removeAll { $0.id == attachment.id }
                    }
                }
            }
            if let warning = ComposerAttachment.contextWarning(
                attachmentTokens: pendingAttachments.reduce(0) { $0 + $1.tokenEstimate },
                contextLength: aiManager.contextWindow(of: chatModel),
                backend: aiManager.currentBackend,
                serverWindow: aiManager.currentBackend == .openAICompatible ? aiManager.knownWindow(of: nil, model: chatModel) : nil,
                isModelsLimit: aiManager.isAtModelsLimit(chatModel)
            ) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if pendingAttachments.contains(where: { $0.source != nil }) {
                        Button("Add to Knowledge Base Instead") {
                            for attachment in pendingAttachments where attachment.source != nil {
                                addToKnowledgeBase(attachment)
                            }
                        }
                        .buttonStyle(.link)
                        .font(AppTheme.Typography.captionSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private func dictationAttributedString(prefix: String, space: String, dictated: String) -> AttributedString {
        var result = AttributedString(prefix)
        result.foregroundColor = AppTheme.Colors.textPrimary
        result += AttributedString(space)
        var dictatedPart = AttributedString(dictated)
        dictatedPart.foregroundColor = AppTheme.Colors.textTertiary
        result += dictatedPart
        return result
    }

    // MARK: - File Attachment
    
    /// A suggestion's opening words in the message box, ready to finish.
    private func startSuggestion(_ text: String) {
        inputText = text
        isInputFocused = true
    }

    /// Whether anything was picked.
    @discardableResult
    private func pickFile() -> Bool {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image, .folder]
            + DocumentImporter.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        openPanel.allowsMultipleSelection = true
        openPanel.canChooseDirectories = true
        openPanel.canCreateDirectories = false
        openPanel.title = "Select files or a folder to attach"

        guard openPanel.runModal() == .OK, !openPanel.urls.isEmpty else { return false }
        for url in openPanel.urls { attachFile(at: url) }
        return true
    }

    /// Puts a picture with the message, beside any already there. Another
    /// used to take the place of the first.
    private func attachPicture(_ image: NSImage) {
        guard let picture = optimizeImageForAI(image), !attachedImages.contains(picture) else { return }
        guard attachedImages.count < ChatMessage.maximumImages else {
            hasTooManyPictures = true
            return
        }
        attachedImages.append(picture)
        isInputFocused = true // to ask about it
    }

    /// The pictures going with the message, each with a button to take it off.
    private var attachedPictures: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                ForEach(Array(attachedImages.enumerated()), id: \.offset) { index, data in
                    // Decoded once, not on every keystroke in the field.
                    if let image = DecodedImageCache.shared.image(forKey: "composer-" + DecodedImageCache.fingerprint(of: data), make: { NSImage(data: data) }) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel(attachedImages.count == 1 ? "Attached image" : "Attached image \(index + 1)")
                            .overlay(alignment: .topTrailing) {
                                Button { removePicture(data) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 14))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(AppTheme.Colors.backgroundPrimary, AppTheme.Colors.textSecondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove image")
                                .accessibilityLabel(attachedImages.count == 1 ? "Remove image" : "Remove image \(index + 1)")
                                .offset(x: 5, y: -5)
                            }
                    }
                }
                Spacer(minLength: 0)
            }
            if hasTooManyPictures {
                Text("A message takes up to \(ChatMessage.maximumImages) pictures; the rest weren't added.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            if !isVisionCompatible {
                Text("This model may not read images. Try qwen3.5 or gemma4.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private func removePicture(_ picture: Data) {
        attachedImages.removeAll { $0 == picture }
        hasTooManyPictures = false
    }

    /// Attaches a picked or dropped file. Images go to the model's vision
    /// input; anything else is read as the knowledge base reads it (PDF, with
    /// OCR for scans, Office and OpenDocument files, EPUB, HTML, RTF, code,
    /// plain text) and added to the message. Only images, PDFs and plain text
    /// used to be accepted, a scanned PDF came through empty, and failures
    /// went unreported.
    private func attachFile(at url: URL) {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .image) == true, let image = ModelImage.picture(at: url) {
            attachPicture(image)
            return
        }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
           type?.conforms(to: .package) != true {
            attachFolder(at: url)
            return
        }
        let name = url.lastPathComponent
        readingAttachmentName = name
        isInputFocused = true
        Task { @MainActor in
            let text = await DocumentImporter.extractTextInBackground(from: url)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if readingAttachmentName == name { readingAttachmentName = nil }
            guard let text, !text.isEmpty else {
                ChatAttachmentFailure.show(
                    fileName: name,
                    reason: DocumentImporter.isTooLargeToRead(url)
                        ? "It’s over 50 MB, more than LocalMind reads as text. Attach part of it instead."
                        : DocumentImporter.isPasswordProtected(url)
                            ? "It needs a password to open. Save a copy without one and attach that."
                            : nil
                )
                return
            }
            appendAttachment(named: name, text: text, source: url)
        }
    }

    /// A dropped folder: the files in it LocalMind reads, as one attachment,
    /// each under its path. A folder used to fail as having no text.
    /// Pictures are left out; reading each one's text would take minutes.
    private func attachFolder(at url: URL) {
        let name = url.lastPathComponent
        readingAttachmentName = name
        isInputFocused = true
        Task { @MainActor in
            defer { if readingAttachmentName == name { readingAttachmentName = nil } }
            let found = await Task.detached(priority: .userInitiated) {
                DocumentImporter.collectSupportedFiles(from: [url]).filter {
                    UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) != true
                }
            }.value
            var files: [(path: String, text: String)] = []
            var characters = 0
            var read = 0
            for file in found.prefix(ComposerAttachment.folderFileLimit) {
                guard characters < ComposerAttachment.characterLimit else { break }
                read += 1
                guard let text = await DocumentImporter.extractTextInBackground(from: file)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                files.append((ComposerAttachment.relativePath(of: file, in: url), text))
                characters += text.count
            }
            guard !files.isEmpty else {
                ChatAttachmentFailure.show(fileName: name, reason: "There's nothing in it LocalMind can read. It reads documents, emails, subtitles, notebooks, code and plain-text files; pictures in a folder are left out.")
                return
            }
            pendingAttachments = ComposerAttachment.adding(
                .folder(named: name, files: files, skipped: found.count - read, source: url),
                to: pendingAttachments
            )
        }
    }

    /// Downloads a dropped web link and attaches the page's readable text.
    private func attachWebPage(_ url: URL) {
        let name = url.host ?? url.absoluteString
        readingAttachmentName = name
        isInputFocused = true
        Task { @MainActor in
            defer { if readingAttachmentName == name { readingAttachmentName = nil } }
            do {
                let page = try await WebPageImporter.fetch(url)
                appendAttachment(named: page.name, text: page.text, source: url)
            } catch {
                ChatAttachmentFailure.show(fileName: url.absoluteString, reason: error.localizedDescription)
            }
        }
    }

    /// Turns a chip back into text in the message box, to edit it.
    private func moveToMessageBox(_ attachment: ComposerAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
        if !inputText.isEmpty, !inputText.hasSuffix("\n") { inputText += "\n\n" }
        inputText += attachment.editableText
        isInputFocused = true
    }

    /// Puts an attachment's text with the message being written, as a chip.
    private func appendAttachment(named name: String, text: String, source: URL? = nil) {
        pendingAttachments = ComposerAttachment.adding(
            ComposerAttachment(name: name, fullText: text, source: source),
            to: pendingAttachments
        )
    }

    /// Puts a chip's file or page, all of it, into the knowledge base and
    /// turns the knowledge base on, so a question gets the passages that
    /// matter instead of as much of the file as fits.
    private func addToKnowledgeBase(_ attachment: ComposerAttachment) {
        guard let source = attachment.source else { return }
        pendingAttachments.removeAll { $0.id == attachment.id }
        let name = attachment.name
        readingAttachmentName = name
        isInputFocused = true
        Task { @MainActor in
            defer { if readingAttachmentName == name { readingAttachmentName = nil } }
            var added = false
            if source.hasDirectoryPath || (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let files = await Task.detached(priority: .userInitiated) {
                    DocumentImporter.collectSupportedFiles(from: [source])
                }.value
                // Named by path, so two README.md files don't replace each
                // other.
                let folderName = source.lastPathComponent
                for file in files {
                    let documentName = folderName + "/" + ComposerAttachment.relativePath(of: file, in: source)
                    if let text = await DocumentImporter.extractTextInBackground(from: file),
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       await KnowledgeBaseStore.shared.addDocument(name: documentName, text: text) > 0 {
                        added = true
                    }
                }
            } else if source.isFileURL {
                if let text = await DocumentImporter.extractTextInBackground(from: source),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    added = await KnowledgeBaseStore.shared.addDocument(name: name, text: text) > 0
                }
            } else if let page = try? await WebPageImporter.fetch(source) {
                added = await KnowledgeBaseStore.shared.addDocument(
                    name: page.name, text: page.text, webAddress: source.absoluteString
                ) > 0
            }
            if added {
                useKnowledgeBase = true
            } else {
                pendingAttachments.append(attachment)
                ChatAttachmentFailure.show(
                    fileName: name,
                    reason: "The embedding model may not be available right now, or the file or page can't be read any more. It's still attached to your message.",
                    headline: "“\(name)” couldn't be added to the knowledge base"
                )
            }
        }
    }
}

/// The day headings in a chat, worked out again only when its messages
/// change or the day turns, not on every keystroke.
final class ChatDayDividers {
    private var key: Int?
    private var cached: [UUID: String] = [:]

    func dividers(in messages: [ChatMessage]) -> [UUID: String] {
        var hasher = Hasher()
        hasher.combine(messages.count)
        hasher.combine(messages.first?.id)
        hasher.combine(messages.last?.id)
        hasher.combine(Calendar.current.startOfDay(for: Date()))
        let key = hasher.finalize()
        if key != self.key {
            self.key = key
            cached = Conversation.dayDividers(in: messages)
        }
        return cached
    }
}

/// The header's token count, kept until the messages change. It tokenizes
/// every message, and worked out in the view's body it ran again with each
/// keystroke in the message box: a chat holding a long file made typing lag.
/// Each message is counted once: with every new one the whole chat used to be
/// tokenized again, a noticeable hitch in a long chat.
final class ConversationTokenCounter {
    private var key: Int?
    private var cachedTokens = 0
    private var perMessage: [UUID: (size: Int, tokens: Int)] = [:]

    func tokens(in messages: [ChatMessage]) -> Int {
        var hasher = Hasher()
        for message in messages {
            hasher.combine(message.id)
            hasher.combine(message.content.utf8.count)
        }
        let key = hasher.finalize()
        if key != self.key {
            self.key = key
            // Without hidden <think> blocks (in messages saved by older
            // builds), so the count reflects what the user actually sees.
            var counted: [UUID: (size: Int, tokens: Int)] = [:]
            for message in messages {
                let size = message.content.utf8.count
                if let known = perMessage[message.id], known.size == size {
                    counted[message.id] = known
                } else {
                    counted[message.id] = (size, TokenEstimator.estimate(message.content.strippingThinkBlocks))
                }
            }
            perMessage = counted
            cachedTokens = counted.values.reduce(0) { $0 + $1.tokens }
        }
        return cachedTokens
    }
}

// MARK: - HTML Escaping

private extension String {
    var htmlEscaped: String {
        self
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - Image Optimization Helper

/// An attached image the way vision models get it — see `ModelImage`.
@MainActor
private func optimizeImageForAI(_ image: NSImage) -> Data? {
    ModelImage.jpegData(from: image)
}

#if os(macOS)
final class PDFExportCoordinator: NSObject, WKNavigationDelegate {
    /// Exports in progress. Nothing else holds the off-screen web view, and
    /// one that's freed mid-load never finishes — the export used to produce
    /// no file at all. Each entry removes itself when it's done.
    private static var inFlight: Set<PDFExportCoordinator> = []

    private let completion: (Result<Data, Error>) -> Void
    /// As wide as the export's text column and its padding, so the page is
    /// scaled to the paper's width with no empty band either side.
    private let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 1100))

    /// Renders `html` as a PDF on pages of the paper size in the print
    /// settings, and hands it to `completion` on the main actor.
    static func render(html: String, completion: @escaping (Result<Data, Error>) -> Void) {
        let coordinator = PDFExportCoordinator(completion: completion)
        inFlight.insert(coordinator)
        coordinator.webView.navigationDelegate = coordinator
        coordinator.webView.loadHTMLString(html, baseURL: nil)
    }

    static func export(html: String, to url: URL) {
        render(html: html) { result in
            do {
                try result.get().write(to: url, options: .atomic)
            } catch {
                ChatExportFailure.show(error)
            }
        }
    }

    /// Opens the print panel for the same pages the PDF export writes, so a
    /// printout and an exported PDF look alike.
    static func printChat(html: String, title: String) {
        render(html: html) { result in
            do {
                guard let document = PDFDocument(data: try result.get()),
                      let operation = document.printOperation(for: NSPrintInfo.shared,
                                                              scalingMode: .pageScaleDownToFit,
                                                              autoRotate: false) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                operation.jobTitle = title
                if let window = NSApp.keyWindow {
                    operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
                } else {
                    operation.run()
                }
            } catch {
                ChatExportFailure.show(error, printing: true)
            }
        }
    }

    private init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    private func finish(_ result: Result<Data, Error>) {
        completion(result)
        Self.inFlight.remove(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Where the lines are, so page breaks can go between them.
        webView.evaluateJavaScript(PDFPagination.layoutScript) { [self] json, _ in
            let paperSize = NSPrintInfo.shared.paperSize
            let pages = (json as? String)
                .flatMap(PDFPagination.layout(fromJSON:))
                .map { PDFPagination.pageRects(for: $0, paperSize: paperSize) } ?? []
            if pages.isEmpty {
                captureWhole()
            } else {
                capture(pages[...], paperSize: paperSize, into: [])
            }
        }
    }

    /// Captures each page's stretch of the chat in turn, then lays them out
    /// on paper. createPDF on its own makes one page as tall as the chat,
    /// which prints as a thin strip; a capture of just one stretch holds
    /// only what's drawn there, so a page's text is only the text you see.
    private func capture(_ pages: ArraySlice<CGRect>, paperSize: CGSize, into captures: [Data]) {
        guard let page = pages.first else {
            Task {
                let pdf = await Task.detached(priority: .userInitiated) {
                    PDFPagination.compose(captures, paperSize: paperSize)
                }.value
                if let pdf {
                    finish(.success(pdf))
                } else {
                    finish(.failure(CocoaError(.fileWriteUnknown)))
                }
            }
            return
        }
        let configuration = WKPDFConfiguration()
        configuration.rect = page
        webView.createPDF(configuration: configuration) { [self] result in
            switch result {
            case .success(let data):
                capture(pages.dropFirst(), paperSize: paperSize, into: captures + [data])
            case .failure:
                captureWhole()
            }
        }
    }

    /// The whole chat as createPDF draws it, for when it couldn't be
    /// captured page by page.
    private func captureWhole() {
        webView.createPDF(configuration: WKPDFConfiguration()) { [self] result in
            finish(result)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}

/// Tells the user an export didn't happen. Write failures used to be
/// swallowed, leaving them to find out when the file wasn't there.
enum ChatAttachmentFailure {
    static func show(fileName: String, reason: String? = nil, headline: String? = nil) {
        let alert = NSAlert()
        alert.messageText = headline ?? "“\(fileName)” couldn't be attached"
        alert.informativeText = reason ?? "LocalMind couldn't find any text in it. It reads PDFs (scans included), Word, PowerPoint, Excel, CSV, OpenDocument, EPUB, HTML, RTF, emails, subtitles, Jupyter notebooks, code and plain-text files, and images."
        alert.alertStyle = .warning
        alert.runModal()
    }
}

enum ChatExportFailure {
    static func show(_ error: Error, printing: Bool = false) {
        let alert = NSAlert()
        alert.messageText = printing ? "The chat couldn't be printed" : "The chat couldn't be exported"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }
}
#endif

struct SystemPromptEditor: View {
    @State private var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initial: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initial)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("System Prompt Override")
                        .font(AppTheme.Typography.headline)
                    Text("Leave empty to use the global default. Saves with this conversation only.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            TextEditor(text: $text)
                .accessibilityLabel("System prompt")
                .font(.system(size: 13))
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AppTheme.Colors.backgroundSecondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppTheme.Colors.border, lineWidth: 1)
                )
            HStack {
                Button("Reset to default") { text = "" }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 520, height: 420)
    }
}

// MARK: - Model Comparison

/// Captures everything needed to reproduce an assistant turn under a different
/// model, without mutating the conversation until the user commits a choice.
struct ModelComparisonRequest: Identifiable {
    let id = UUID()
    let messageID: UUID
    /// The chat up to the question being answered.
    let conversation: Conversation
    let agent: Agent?
    let originalContent: String
    /// The model that wrote it, when that was noted.
    var answeredBy: String?

    /// The model to offer first: one that didn't write the answer. The first
    /// in the list was, often the very model being compared against.
    nonisolated static func firstChoice(among models: [String], answeredBy: String?) -> String {
        models.first { $0 != answeredBy } ?? models.first ?? ""
    }
}

/// Side-by-side comparison: the existing answer on the left, a freshly streamed
/// answer from a chosen model on the right. The user keeps one or the other.
struct ModelCompareView: View {
    let request: ModelComparisonRequest
    let aiManager: AIServiceManager
    let generationService: ChatGenerationService
    let candidateModels: [String]
    /// The alternative's full text (reasoning included) and what it came with.
    let onReplace: (String, AnswerDetails) -> Void
    let onClose: () -> Void

    @State private var selectedModel: String = ""
    @State private var altContent: String = ""
    @State private var isGenerating = false
    @State private var didFinish = false
    /// The alternative ended in an error, so there's nothing to adopt.
    @State private var didFail = false
    @State private var altDetails = AnswerDetails()
    @State private var genTask: Task<Void, Never>?
    @State private var altPacer: TextPacer?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compare Models")
                        .font(AppTheme.Typography.headline)
                    Text("Answer the same prompt with another model, then keep the one you prefer.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                if candidateModels.isEmpty {
                    Text("The active backend exposes no selectable models to compare against.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Model to compare", selection: $selectedModel) {
                        ForEach(candidateModels, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()

                    Button(isGenerating ? "Generating…" : (didFinish ? "Regenerate" : "Generate")) {
                        generate()
                    }
                    .disabled(isGenerating || selectedModel.isEmpty)
                }
                Spacer()
            }

            HStack(alignment: .top, spacing: 0) {
                compareColumn(title: "Current answer", text: request.originalContent, accent: false, showSpinner: false)
                Divider()
                compareColumn(
                    title: selectedModel.isEmpty ? "Alternative" : selectedModel,
                    text: altContent.isEmpty && !isGenerating ? "Press Generate to produce an alternative." : altAnswer,
                    accent: true,
                    showSpinner: isGenerating && altAnswer.isEmpty
                )
            }
            .frame(maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 8).stroke(AppTheme.Colors.border, lineWidth: 1)
            }

            HStack {
                Spacer()
                Button("Keep current", action: onClose)
                Button("Use alternative") { onReplace(altContent, altDetails) }
                    .buttonStyle(.borderedProminent)
                    .help("Show the alternative in place of this answer; the original stays a click away in ‹ ›")
                    .disabled(altAnswer.isEmpty || isGenerating || !didFinish || didFail)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 820, height: 560)
        .onAppear {
            selectedModel = ModelComparisonRequest.firstChoice(among: candidateModels, answeredBy: request.answeredBy)
        }
        .onDisappear { genTask?.cancel() }
    }

    private func compareColumn(title: String, text: String, accent: Bool, showSpinner: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary)
                .lineLimit(1)
            ScrollView {
                if showSpinner {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Generating…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    MessageMarkdownView(text: text)
                        .environment(\.isTextArriving, accent && isGenerating)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The alternative as shown: reasoning stays out of the comparison.
    private var altAnswer: String { altContent.strippingThinkBlocks }

    private func generate() {
        genTask?.cancel()
        altPacer?.discard()
        altContent = ""
        let pacer = TextPacer { altContent += $0 }
        altPacer = pacer
        isGenerating = true
        didFinish = false
        didFail = false
        let model = selectedModel
        altDetails = AnswerDetails()
        altDetails.modelUsed = model
        genTask = Task {
            guard let service = aiManager.currentService else {
                isGenerating = false
                return
            }
            // Asked as the chat asks: with the documents the original had
            // read, and only the messages that fit.
            let serverWindow = await aiManager.loadedWindow(of: model, on: service)
            guard let prepared = await generationService.prepare(
                request.conversation, agent: request.agent, backend: service.backend, serverWindow: serverWindow
            ), !Task.isCancelled else { return }
            if !prepared.sources.isEmpty { altDetails.sources = prepared.sources }
            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            do {
                for try await chunk in service.streamChat(
                    messages: ChatGenerationService.takingTurns(prepared.messages),
                    systemPrompt: prepared.systemPrompt,
                    modelOverride: model,
                    parameters: prepared.parameters,
                    tools: nil
                ) {
                    if Task.isCancelled { break }
                    if case .text(let text) = chunk { pacer.add(text) }
                }
            } catch {
                if Task.isCancelled { return }
                pacer.add("\n\n⚠️ \(AIServiceError.message(for: error))")
                didFail = true
            }
            if Task.isCancelled { return }
            pacer.flush()
            isGenerating = false
            didFinish = true
        }
    }
}

/// A chat for the share menu, written out as Markdown only when it's
/// shared, not each time the chat's header is drawn.
nonisolated struct SharedConversation: Transferable, Sendable {
    let title: String
    let messages: [ChatMessage]

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (shared: SharedConversation) in
            ConversationExport.markdown(title: shared.title, messages: shared.messages)
        })
    }
}

/// The answer coming in, or the typing dots before its first word. A view
/// of its own so that each new word redraws this alone: when the chat read
/// the text itself, every word re-evaluated the whole conversation above it.
private struct StreamingAnswerView: View {
    let generationService: ChatGenerationService
    let conversationID: UUID
    let voiceManager: VoiceManager
    let isFollowingLatest: Bool
    let proxy: ScrollViewProxy

    /// The same for the typing dots and the text. The dots had another, so a
    /// message sent from further up stayed out of sight until the first word
    /// of its answer.
    static let scrollID = "streaming"

    var body: some View {
        let text = generationService.streamingText(conversationID)
        Group {
            if text.isEmpty {
                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: "sparkles")
                        .accessibilityHidden(true)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .frame(width: 28, height: 28)
                        .background {
                            Circle()
                                .fill(AppTheme.Colors.accentPrimary.opacity(0.12))
                        }
                    FirstWordWait(generationService: generationService, conversationID: conversationID)
                    Spacer()
                }
            } else {
                MessageBubble(
                    message: preview(of: text),
                    isStreaming: true,
                    onPlay: { voiceManager.readAlong(text) }
                )
            }
        }
        .onChange(of: text) { _, text in
            if voiceManager.isReadingAlong { voiceManager.follow(text, isWhole: false) }
            guard isFollowingLatest else { return }
            proxy.scrollTo(Self.scrollID, anchor: .bottom)
        }
    }

    /// The in-progress answer as a message, carrying the answering agent's
    /// attribution so the streaming bubble is labeled like the final one.
    /// Reasoning is split out live, so while the model is still inside a
    /// <think> block the bubble shows a "Thinking…" disclosure, not raw tags.
    private func preview(of text: String) -> ChatMessage {
        let (reasoning, answer) = text.separatingThinkBlocks
        var message = ChatMessage(role: .assistant, content: answer)
        message.reasoning = reasoning
        let attribution = generationService.liveAttribution(conversationID)
        message.agentName = attribution.name
        message.agentEmoji = attribution.emoji
        return message
    }
}

/// What was searched for in the sidebar, by the chat opened from the
/// results, so that chat's Find starts on it. Taken by the chat that opens.
enum PendingChatFind {
    static var queries: [UUID: String] = [:]
}

/// Where the chat is scrolled to, for telling a reader's scroll from the
/// chat growing under them.
nonisolated struct ChatScrollSpot: Equatable {
    /// How far down the chat the view starts.
    var top: CGFloat
    /// How much of the chat is below the view.
    var fromBottom: CGFloat

    init(top: CGFloat, fromBottom: CGFloat) {
        self.top = top
        self.fromBottom = fromBottom
    }

    init(_ geometry: ScrollGeometry) {
        top = geometry.contentOffset.y
        fromBottom = geometry.contentSize.height - geometry.visibleRect.maxY
    }

    /// Close enough to the end to count as reading the latest message.
    static let nearBottom: CGFloat = 60

    /// Following resumes at the bottom and stops when the reader scrolls up;
    /// the chat growing below the view, which leaves `top` where it was,
    /// changes neither.
    static func follows(was following: Bool, from old: ChatScrollSpot, to new: ChatScrollSpot) -> Bool {
        if new.fromBottom < nearBottom { return true }
        if new.top < old.top - 1 { return false }
        return following
    }
}
