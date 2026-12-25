//
//  SettingsView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Speech
import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// App settings panel
struct SettingsView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let mcpService: MCPService?
    let profileStore: ProfileStore
    let scheduleService: ScheduleService

    @State private var selectedTab: SettingsTab = .general
    /// The tab something outside asks for. Watched, not read once on opening:
    /// with Settings already open, "Manage agents…" brought it forward on
    /// whatever tab it was on.
    @AppStorage(SettingsView.deepLinkTabKey) private var requestedTab: String?
    @State private var importStatus: String = ""
    @State private var isImporting = false
    /// What the data folder takes on disk; nil until it's been measured.
    @State private var dataFolderSize: Int64?
    @State private var confirmingClearHistory = false
    @State private var confirmingClearProfileHistory = false

    /// Optional deep-link tab. Anything in the app that wants Settings to
    /// land on a specific tab writes the tab's rawValue to this UserDefaults
    /// key BEFORE opening Settings; SettingsView reads it once on appear
    /// and then clears it so the next open isn't pinned to the same tab.
    static let deepLinkTabKey = "settingsDeepLinkTab"
    
    // New AppStorage bindings
    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode: Bool = true
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystemAppearance: Bool = false
    @AppStorage(MessageTextSize.storageKey) private var messageTextSize = MessageTextSize.standard
    @AppStorage(OllamaAddress.storageKey) private var ollamaAddress = ""
    @AppStorage(OllamaKeepAlive.storageKey) private var ollamaKeepAlive = OllamaKeepAlive.standard
    @AppStorage(AppLayout.storageKey) private var layoutRaw: String = AppLayout.classic.rawValue
    @AppStorage("bubbleWindowAlwaysOnTop") private var bubbleWindowAlwaysOnTop: Bool = false
    @AppStorage("autoReadResponses") private var autoReadResponses: Bool = false
    @AppStorage(DictationLanguage.key) private var dictationLanguage = ""
    private static let dictationLanguages = SFSpeechRecognizer.supportedLocales()
        .map { DictationLanguage.standard($0.identifier) }
        .map { (id: $0, name: DictationLanguage.name(of: $0)) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    @AppStorage(SpotlightChats.enabledKey) private var chatsInSpotlight = false
    @AppStorage(AnswerNotifier.enabledKey) private var notifyWhenAnswerReady: Bool = true
    @AppStorage(UpdaterService.automaticChecksKey) private var automaticUpdateChecks: Bool = false
    @AppStorage("enableGlobalShortcut") private var enableGlobalShortcut: Bool = false
    @AppStorage("defaultSystemPrompt") private var defaultSystemPrompt: String = ChatGenerationService.standardRules
    @AppStorage("contextMessageLimit") private var contextMessageLimit = ChatGenerationService.defaultMessageLimit
    @AppStorage(FollowUpQuestions.settingKey) private var suggestsFollowUps = true
    @AppStorage("rememberPastChats") private var rememberPastChats: Bool = false
    @State private var memoryEntryCount = 0
    @State private var confirmingForget = false
    
    enum SettingsTab: String, CaseIterable {
        case general = "General"
        case profile = "Profile"
        case providers = "Providers"
        case chat = "Chat"
        case data = "Data"
        case agents = "Agents"
        case automations = "Automations"
        case customTools = "Tools"
        case mcp = "MCP"
        case usage = "Usage"
        case about = "About"

        var icon: String {
            switch self {
            case .general: return "gear"
            case .profile: return "person.crop.circle"
            case .providers: return "network"
            case .chat: return "message"
            case .data: return "lock.shield"
            case .agents: return "person.3"
            case .automations: return "clock.badge"
            case .customTools: return "hammer"
            case .mcp: return "server.rack"
            case .usage: return "chart.bar"
            case .about: return "info.circle"
            }
        }
    }
    
    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem { Label(SettingsTab.general.rawValue, systemImage: SettingsTab.general.icon) }
                .tag(SettingsTab.general)

            ProfileSettingsView(profileStore: profileStore, dataStore: dataStore)
                .tabItem { Label(SettingsTab.profile.rawValue, systemImage: SettingsTab.profile.icon) }
                .tag(SettingsTab.profile)

            providersTab
                .tabItem { Label(SettingsTab.providers.rawValue, systemImage: SettingsTab.providers.icon) }
                .tag(SettingsTab.providers)
            
            chatTab
                .tabItem { Label(SettingsTab.chat.rawValue, systemImage: SettingsTab.chat.icon) }
                .tag(SettingsTab.chat)
            
            dataTab
                .tabItem { Label(SettingsTab.data.rawValue, systemImage: SettingsTab.data.icon) }
                .tag(SettingsTab.data)
            
            AgentSettingsView(dataStore: dataStore, aiManager: aiManager)
                .tabItem { Label(SettingsTab.agents.rawValue, systemImage: SettingsTab.agents.icon) }
                .tag(SettingsTab.agents)

            AutomationsSettingsView(scheduleService: scheduleService, dataStore: dataStore, aiManager: aiManager)
                .tabItem { Label(SettingsTab.automations.rawValue, systemImage: SettingsTab.automations.icon) }
                .tag(SettingsTab.automations)

            CustomToolSettingsView(dataStore: dataStore, aiManager: aiManager)
                .tabItem { Label(SettingsTab.customTools.rawValue, systemImage: SettingsTab.customTools.icon) }
                .tag(SettingsTab.customTools)
            
            if let mcpService {
                MCPSettingsView(mcpService: mcpService, aiManager: aiManager)
                    .tabItem { Label("MCP Servers", systemImage: "server.rack") }
                    .tag(SettingsTab.mcp)
            }
            
            UsageInsightsView(dataStore: dataStore)
                // Starts over for the next person: left open, it went on
                // showing the last one's numbers.
                .id(profileStore.currentProfile?.id)
                .tabItem { Label(SettingsTab.usage.rawValue, systemImage: SettingsTab.usage.icon) }
                .tag(SettingsTab.usage)

            aboutTab
                .tabItem { Label(SettingsTab.about.rawValue, systemImage: SettingsTab.about.icon) }
                .tag(SettingsTab.about)
        }
        .frame(width: 720, height: 580)
        .onChange(of: requestedTab, initial: true) { consumeDeepLinkIfAny() }
    }

    /// Reads the one-shot deep-link tab key set by callers like the
    /// sidebar avatar's "Manage Profile" item, jumps the TabView there,
    /// and then clears the key so the next Settings open uses whichever
    /// tab the user last picked.
    private func consumeDeepLinkIfAny() {
        guard let raw = UserDefaults.standard.string(forKey: Self.deepLinkTabKey),
              let tab = SettingsTab(rawValue: raw) else { return }
        selectedTab = tab
        UserDefaults.standard.removeObject(forKey: Self.deepLinkTabKey)
    }
    
    /// Light, Dark, or following macOS, over the two stored keys.
    private var appearanceSelection: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(matchSystem: matchSystemAppearance, isDarkMode: isDarkMode) },
            set: { choice in
                let stored = choice.storedValues(currentDarkMode: isDarkMode)
                matchSystemAppearance = stored.matchSystem
                isDarkMode = stored.isDarkMode
            }
        )
    }

    // MARK: - General Tab
    private var generalTab: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: appearanceSelection) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                AccentPicker()

                Toggle("Black background in dark mode", isOn: Bindable(ThemeChoice.shared).isBlack)
                    .help("Black instead of dark grey, for an OLED screen or a dark room.")

                Picker("Text size", selection: $messageTextSize) {
                    ForEach(MessageTextSize.steps, id: \.self) { size in
                        Text(size == MessageTextSize.standard ? "\(Int(size)) pt (standard)" : "\(Int(size)) pt")
                            .tag(size)
                    }
                }
                .help("The size of the text in conversations. View → Bigger Text (⌘+) and Smaller Text (⌘−) change it too.")

                Picker("Layout", selection: $layoutRaw) {
                    ForEach(AppLayout.allCases) { option in
                        Label(option.displayName, systemImage: option.icon)
                            .tag(option.rawValue)
                    }
                }
                .pickerStyle(.inline)

                Text(AppLayout(rawValue: layoutRaw)?.summary ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            Section("Window Behavior") {
                OpenAtLoginToggle()
                Toggle("Bubble Window Always on Top", isOn: $bubbleWindowAlwaysOnTop)
                    .onChange(of: bubbleWindowAlwaysOnTop) { _, _ in
                        BubbleWindowController.shared.updateWindowLevel()
                    }
            }
            
            Section("Voice") {
                Toggle("Auto-read AI Responses", isOn: $autoReadResponses)
                    .help("Reads each answer aloud as it's written. Esc in the message box stops it.")
                Picker("Dictation language", selection: $dictationLanguage) {
                    Text("Automatic").tag("")
                    ForEach(Self.dictationLanguages, id: \.id) { language in
                        Text(language.name).tag(language.id)
                    }
                }
                .help("What dictation, Voice Mode and attached recordings are listened to in. Automatic goes by the languages in System Settings → General → Language & Region.")
                SpokenVoiceSettings()
            }

            Section("Notifications") {
                Toggle("Notify when an answer is ready while LocalMind is in the background", isOn: $notifyWhenAnswerReady)
                Text("The Dock icon also counts the answers that came in while you were away.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            
            Section("Spotlight") {
                Toggle("Find chats with Spotlight", isOn: $chatsInSpotlight)
                    .onChange(of: chatsInSpotlight) { SpotlightChats.shared.updateSoon() }
                Text("Puts your chats, but not temporary ones, in this Mac’s own search index. They leave it when you turn this off or sign out.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }

            Section("Hotkeys") {
                Toggle("Enable Global Shortcut", isOn: $enableGlobalShortcut)
                HotkeyRecorderRow()
                Text("Summons the LocalMind floating bubble from anywhere. Use ⌘, ⌥ or ⌃ in the shortcut, or a function key on its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
    
    // MARK: - Providers Tab

    /// The model the active backend is answering with, if it exposes one.
    private var activeProviderModel: String? {
        switch aiManager.currentBackend {
        case .ollama: return aiManager.selectedOllamaModel
        case .openAICompatible: return aiManager.selectedOpenAIModel
        case .appleFoundationModels: return "On-device (Foundation Models)"
        case .none: return nil
        }
    }

    /// Where the active backend lives.
    private var activeProviderServer: String? {
        switch aiManager.currentBackend {
        case .ollama: return OllamaAddress.current.absoluteString
        case .openAICompatible: return "\(aiManager.openAIServerName) — \(aiManager.connectedServerAddress ?? aiManager.openAIServerURL)"
        case .appleFoundationModels: return "This Mac"
        case .none: return nil
        }
    }

    private var availableModelCount: Int? {
        switch aiManager.currentBackend {
        case .ollama: return aiManager.availableModels.count
        case .openAICompatible: return aiManager.availableOpenAIModels.count
        case .appleFoundationModels, .none: return nil
        }
    }

    private func providerDetailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private var providersTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                // Current status — full details inline. (The sidebar's
                // StatusBadge is a bare dot with a hover popover, which reads
                // as broken in a settings pane.)
                GroupBox("Current Status") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        HStack {
                            Circle()
                                .fill(aiManager.currentBackend != .none
                                      ? AppTheme.Colors.statusOnline
                                      : AppTheme.Colors.statusOffline)
                                .frame(width: 9, height: 9)
                            Text(aiManager.statusMessage)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            if aiManager.isCheckingAvailability {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(.trailing, 8)
                            }
                            Button("Refresh") {
                                Task { await aiManager.refresh() }
                            }
                            .disabled(aiManager.isCheckingAvailability)
                        }

                        if aiManager.currentBackend == .none { OpenModelAppButtons() }

                        if aiManager.currentBackend != .none {
                            Divider()
                            Grid(alignment: .leading, horizontalSpacing: AppTheme.Spacing.xl, verticalSpacing: 6) {
                                providerDetailRow("Backend", aiManager.currentBackend.rawValue)
                                if let model = activeProviderModel {
                                    providerDetailRow("Active model", model)
                                }
                                if let server = activeProviderServer {
                                    providerDetailRow("Server", server)
                                }
                                if let modelCount = availableModelCount {
                                    providerDetailRow("Models available", "\(modelCount)")
                                }
                                let toolCount = aiManager.getAvailableTools().count
                                if toolCount > 0 {
                                    providerDetailRow("MCP tools", "\(toolCount) connected")
                                }
                            }
                        }
                    }
                    .padding(AppTheme.Spacing.sm)
                }
                
                // Backend preference
                GroupBox("Preferred Backend") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        Picker("Backend:", selection: Binding(
                            // nil is a choice of its own. It used to show as
                            // Apple Intelligence, whatever was connected, and
                            // couldn't be gone back to.
                            get: { aiManager.preferredBackend },
                            set: { aiManager.preferredBackend = $0 }
                        )) {
                            Text("Automatic").tag(AIBackend?.none)
                            Text("Apple Intelligence").tag(Optional(AIBackend.appleFoundationModels))
                            Text("Ollama").tag(Optional(AIBackend.ollama))
                            Text("OpenAI Compatible").tag(Optional(AIBackend.openAICompatible))
                        }
                        .pickerStyle(.segmented)
                        
                        Text(aiManager.preferredBackend == nil
                             ? "Connects to the first one it finds: Apple Intelligence, then Ollama, then an OpenAI-compatible server."
                             : "The app will try your preferred backend first, then auto-detect others if unavailable.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppTheme.Spacing.sm)
                }
                
                // Ollama settings
                if aiManager.preferredBackend == .ollama || (aiManager.preferredBackend == nil && aiManager.currentBackend == .ollama) {
                    GroupBox("Ollama Settings") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            if !aiManager.chatOllamaModels.isEmpty {
                                Picker("Model:", selection: Binding(
                                    get: { aiManager.selectedOllamaModel },
                                    set: { newValue in
                                        Task { await aiManager.selectModel(newValue, for: .ollama) }
                                    }
                                )) {
                                    ForEach(aiManager.chatOllamaModels) { model in
                                        Text("\(model.name) (\(model.formattedSize))")
                                            .tag(model.name)
                                    }
                                }
                            } else {
                                Picker("Model:", selection: .constant("Fetching...")) {
                                    Text(aiManager.isCheckingAvailability ? "Fetching models..." : "No models found.")
                                        .tag("Fetching...")
                                }
                                .disabled(true)
                            }

                            HStack {
                                Text("Address:")
                                    .font(.caption)
                                TextField(OllamaAddress.standard.absoluteString, text: $ollamaAddress)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .accessibilityLabel("Ollama address")
                                    .onSubmit { Task { await aiManager.refresh() } }

                                Button("Connect") {
                                    Task { await aiManager.refresh() }
                                }
                                .controlSize(.small)
                            }
                            Text("Leave it empty for Ollama on this Mac. For one on another computer, type that computer's address, such as 192.168.1.20, and turn on “Expose Ollama to the network” in Ollama's settings there.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Picker("Keep in memory:", selection: $ollamaKeepAlive) {
                                ForEach(OllamaKeepAlive.options, id: \.value) { option in
                                    Text(option.label).tag(option.value)
                                }
                            }
                            Text("How long a model stays loaded after an answer, so the next one starts at once. A shorter time gives the memory back to other apps sooner.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(AppTheme.Spacing.sm)
                    }
                }
                
                // OpenAI-compatible server settings
                if aiManager.preferredBackend == .openAICompatible || (aiManager.preferredBackend == nil && aiManager.currentBackend == .openAICompatible) {
                    GroupBox("OpenAI-Compatible Server") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            Picker("Server:", selection: Binding(
                                get: { aiManager.selectedPresetID },
                                set: { newValue in
                                    aiManager.selectedPresetID = newValue
                                    if let preset = LocalAIServerPreset.presets.first(where: { $0.id == newValue }) {
                                        aiManager.openAIServerURL = preset.defaultURL.absoluteString
                                    }
                                    Task { await aiManager.refresh() }
                                }
                            )) {
                                ForEach(LocalAIServerPreset.presets) { preset in
                                    Text(preset.name).tag(preset.id)
                                }
                            }
                            
                            HStack {
                                Text("URL:")
                                    .font(.caption)
                                TextField("http://localhost:1234", text: Binding(
                                    get: { aiManager.openAIServerURL },
                                    set: { aiManager.openAIServerURL = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit { Task { await aiManager.refresh() } }
                                
                                Button("Connect") {
                                    Task { await aiManager.refresh() }
                                }
                                .controlSize(.small)
                            }

                            HStack {
                                Text("API token:")
                                    .font(.caption)
                                SecureField("Optional", text: Binding(
                                    get: { aiManager.openAIAPIKey },
                                    set: { aiManager.openAIAPIKey = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit { Task { await aiManager.refresh() } }
                            }

                            if let problem = aiManager.configuredServerProblem, !aiManager.isCheckingAvailability {
                                Label(problem, systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if aiManager.selectedPresetID == "lmstudio" {
                                Text("Using LM Studio Bionic? Bionic runs local models through LM Studio, so start LM Studio's local server (the Start LM Studio button above, or Developer → Start Server in LM Studio) and LocalMind connects on port 1234. If \"Require authentication\" is on, paste an API token from LM Studio's Developer page above.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            
                            if !aiManager.chatOpenAIModels.isEmpty {
                                Picker("Model:", selection: Binding(
                                    get: { aiManager.selectedOpenAIModel },
                                    set: { newValue in
                                        Task { await aiManager.selectModel(newValue, for: .openAICompatible) }
                                    }
                                )) {
                                    ForEach(aiManager.chatOpenAIModels) { model in
                                        Text(model.id).tag(model.id)
                                    }
                                }
                            } else {
                                Picker("Model:", selection: .constant("Fetching...")) {
                                    Text(aiManager.isCheckingAvailability ? "Fetching models..." : "No models found.")
                                        .tag("Fetching...")
                                }
                                .disabled(true)
                            }
                        }
                        .padding(AppTheme.Spacing.sm)
                    }
                }

                // In-app model management: pull/delete for Ollama, live
                // catalogue for OpenAI-compatible servers.
                GroupBox("Models") {
                    ModelManagerView(aiManager: aiManager)
                        .padding(AppTheme.Spacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer()
            }
            .padding(AppTheme.Spacing.xl)
        }
    }

    // MARK: - Chat Tab
    private var chatTab: some View {
        Form {
            Section(header: Text("Global Chat Rules"), footer: Text("These rules apply to all standard conversations.")) {
                TextEditor(text: $defaultSystemPrompt)
                    .accessibilityLabel("Global chat rules")
                    .frame(height: 100)
                    .font(.body)
                if defaultSystemPrompt != ChatGenerationService.standardRules {
                    HStack {
                        Spacer()
                        Button("Restore Default") { defaultSystemPrompt = ChatGenerationService.standardRules }
                            .controlSize(.small)
                            .help("Puts back the rules LocalMind came with")
                    }
                }
            }
            
            Section(header: Text("Context Limit"), footer: Text("The most past messages sent along with a question; fewer when they don't fit the model's context window. When a chat outgrows this, its older half is replaced by a summary.")) {
                Picker("Include past messages:", selection: $contextMessageLimit) {
                    Text("5 messages").tag(5)
                    Text("10 messages").tag(10)
                    Text("20 messages").tag(20)
                    Text("50 messages").tag(50)
                }
            }

            Section(header: Text("Follow-ups"), footer: Text("Up to three questions to go on with, under an answer that has just come in. The model is asked for them after it has answered.")) {
                Toggle("Suggest follow-up questions", isOn: $suggestsFollowUps)
            }

            Section(header: Text("Your Day"), footer: Text("“What do I have tomorrow?” or “When is my next dentist appointment?” is looked up in the Calendar and Reminders apps, on this Mac. Only what answers the question goes to the model. The Today window (⌥⌘Y) shows them too.")) {
                CalendarSwitch()
            }

            Section(header: Text("Memory"), footer: Text("Recalls relevant exchanges from your other conversations when you chat, so the AI remembers what you've discussed before. They are found by the words they share with your message, on your Mac.")) {
                Toggle("Remember past conversations", isOn: $rememberPastChats)
                if rememberPastChats {
                    HStack {
                        Text("\(memoryEntryCount) exchange\(memoryEntryCount == 1 ? "" : "s") remembered")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Forget everything…") { confirmingForget = true }
                            .controlSize(.small)
                            .disabled(memoryEntryCount == 0)
                            .help("Forgets what was remembered from your chats. Other profiles' memory is left alone.")
                            .confirmationDialog(
                                "Forget what was remembered from your chats?",
                                isPresented: $confirmingForget,
                                titleVisibility: .visible
                            ) {
                                Button("Forget", role: .destructive) {
                                    ChatMemoryStore.shared.forget(conversations: profileConversationIDs)
                                    memoryEntryCount = 0
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Only what you say from now on is remembered. The chats themselves are kept, and switching this setting off and on again remembers them afresh.")
                            }
                    }
                }
            }
            .onAppear { memoryEntryCount = ChatMemoryStore.shared.entryCount(within: profileConversationIDs) }
            .onChange(of: rememberPastChats) { _, enabled in
                // Backfill the index the moment the feature is switched on.
                guard enabled else { return }
                Task {
                    ChatMemoryStore.shared.allowRemembering(conversations: profileConversationIDs)
                    await ChatMemoryStore.shared.syncAll(dataStore.conversations)
                    memoryEntryCount = ChatMemoryStore.shared.entryCount(within: profileConversationIDs)
                }
            }
            
            Section(header: Text("Generation Parameters")) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack {
                        Text("Temperature: \(aiManager.aiParameters.temperature, specifier: "%.2f")")
                            .frame(width: 140, alignment: .leading)
                        Slider(value: Binding(
                            get: { aiManager.aiParameters.temperature },
                            set: { newValue in
                                var params = aiManager.aiParameters
                                params.temperature = newValue
                                aiManager.aiParameters = params
                            }
                        ), in: 0.0...2.0, step: 0.1)
                        .accessibilityLabel("Temperature")
                    }
                    Text("Higher values make output more random, lower values make it more focused.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack {
                        Text(aiManager.aiParameters.topP.map { "Top-P: \(String(format: "%.2f", $0))" } ?? "Top-P: model's own")
                            .frame(width: 140, alignment: .leading)
                        Slider(value: Binding(
                            get: { aiManager.aiParameters.topP ?? 1.0 },
                            set: { newValue in
                                var params = aiManager.aiParameters
                                params.topP = newValue
                                aiManager.aiParameters = params
                            }
                        ), in: 0.05...1.0, step: 0.05)
                        .accessibilityLabel("Top-P")
                    }
                    Text("Limits tokens to top cumulative probability. 1.0 means no limit; until you move it, each model uses its own setting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Picker("Context window:", selection: Binding(
                        get: { aiManager.isContextAutomatic ? nil : aiManager.aiParameters.contextLength },
                        set: { aiManager.chooseContextLength($0) }
                    )) {
                        Text("Automatic (\(aiManager.automaticContextLength / 1024)K tokens on this Mac)").tag(Int?.none)
                        ForEach([2, 4, 8, 16, 32, 64, 128], id: \.self) { size in
                            Text("\(size)K tokens").tag(Optional(size * 1024))
                        }
                    }
                    Text("How much the model reads at once: the conversation, document excerpts, attached files and memories. Automatic goes by this Mac's memory and chip. Bigger windows use more memory; 64K and 128K suit models made for long text (Llama 3.1, Qwen 2.5 and newer) on a Mac with plenty of it. Ollama applies this directly. LM Studio, llama.cpp and vLLM use the size the model was loaded with, and LocalMind goes by that; for servers that don't say, it fits the conversation to this.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Toggle("Let models think before they answer", isOn: Binding(
                        get: { aiManager.aiParameters.thinksFirst ?? true },
                        set: { newValue in
                            var params = aiManager.aiParameters
                            params.thinksFirst = newValue ? nil : false
                            aiManager.aiParameters = params
                        }
                    ))
                    if aiManager.aiParameters.thinksFirst != false {
                        Toggle("Only briefly, where a model can", isOn: Binding(
                            get: { aiManager.aiParameters.thinksBriefly ?? false },
                            set: { newValue in
                                var params = aiManager.aiParameters
                                params.thinksBriefly = newValue ? true : nil
                                aiManager.aiParameters = params
                            }
                        ))
                        .padding(.leading, AppTheme.Spacing.lg)
                    }
                    Text("For models that can think first, such as Qwen 3.5 and Gemma 4: better at hard questions, slower at easy ones. The light bulb beside a chat's message box changes it for that chat.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Picker("Response length:", selection: Binding(
                        get: { aiManager.aiParameters.maxTokens ?? 0 },
                        set: { newValue in
                            var params = aiManager.aiParameters
                            params.maxTokens = newValue > 0 ? newValue : nil
                            aiManager.aiParameters = params
                        }
                    )) {
                        Text("No limit").tag(0)
                        Text("512 tokens").tag(512)
                        Text("1,024 tokens").tag(1024)
                        Text("2,048 tokens").tag(2048)
                        Text("4,096 tokens").tag(4096)
                        Text("8,192 tokens").tag(8192)
                    }
                    Text("The most an answer can run to. Thinking models count their reasoning against this, so a low limit can cut them off before they answer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                // The only way back to a model's own Top-P once it's moved.
                HStack {
                    Spacer()
                    Button("Restore Defaults") { aiManager.restoreDefaultParameters() }
                        .controlSize(.small)
                        .disabled(aiManager.usesDefaultParameters)
                        .help("Puts temperature, Top-P, context window, thinking and response length back as they were")
                }
            }
        }
        .formStyle(.grouped)
    }
    
    // MARK: - Data Tab
    private var dataTab: some View {
        Form {
            BackupSettings()

            Section("Export") {
                Button("Export All Conversations") {
                    exportAllData()
                }
                Text("Exports all your chat history as a single JSON file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Export as Markdown Files…") {
                    exportMarkdownFiles()
                }
                Text("Saves each of your chats as a Markdown file in a new folder, to read or search in Notes, Obsidian or any text editor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Import") {
                Button("Import Conversations…") {
                    importConversations()
                }
                .disabled(isImporting)
                if let folder = ChatHistoryImport.lmStudioFolder {
                    Button("Import from LM Studio") { importConversations(from: [folder]) }
                        .disabled(isImporting)
                        .help("Brings in the chats LM Studio keeps on this Mac")
                }
                if !importStatus.isEmpty {
                    Text(importStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Adds chats to this profile from a LocalMind or Open WebUI export, or from ChatGPT or Claude: ask for your data in their settings, then pick the zip they send you. Chats already here are kept, and the newer version of each wins.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Storage") {
                LabeledContent("Data folder") {
                    Text(dataFolderSize.map { $0.formatted(.byteCount(style: .file)) } ?? "Measuring…")
                        .foregroundStyle(.secondary)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([dataStore.baseDirectory])
                }
                Text("Conversations, agents, projects, the knowledge base and memory stay on this Mac, in Application Support → LocalMind.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .task {
                let folder = dataStore.baseDirectory
                dataFolderSize = await Task.detached(priority: .utility) {
                    DataStore.diskUsage(of: folder)
                }.value
            }

            Section("Danger Zone") {
                if profileStore.profiles.count > 1, profileStore.currentProfile != nil {
                    Button("Delete This Profile\u{2019}s Chats\u{2026}") {
                        confirmingClearProfileHistory = true
                    }
                    .foregroundStyle(AppTheme.Colors.statusOffline)
                    .confirmationDialog(
                        "Delete \(profileChatCount) chat\(profileChatCount == 1 ? "" : "s")?",
                        isPresented: $confirmingClearProfileHistory,
                        titleVisibility: .visible
                    ) {
                        Button("Delete", role: .destructive) {
                            if let id = profileStore.currentProfile?.id {
                                dataStore.deleteConversations(ownedBy: id)
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Every chat of \u{201C}\(profileStore.currentProfile?.displayName ?? "")\u{201D}, archived ones too, will be permanently deleted. Other profiles keep theirs.")
                    }
                }
                Button("Clear All Chat History") {
                    confirmingClearHistory = true
                }
                .foregroundStyle(AppTheme.Colors.statusOffline)
                Text("This action cannot be undone. It will delete all stored messages, under every profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Delete all \(dataStore.totalConversationCount) conversations?",
            isPresented: $confirmingClearHistory,
            titleVisibility: .visible
        ) {
            Button("Delete Everything", role: .destructive) {
                dataStore.deleteAllConversations()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(profileStore.profiles.count > 1
                 ? "Every conversation across all profiles will be permanently deleted. Export only saves the signed-in profile's chats, so each profile should export its own first."
                 : "Every conversation will be permanently deleted. Consider exporting first.")
        }
    }
    
    /// The signed-in profile's chats, archived ones too: what Memory counts
    /// and forgets here.
    private var profileConversationIDs: Set<UUID> {
        Set(dataStore.conversationsForActiveProfile(includeArchived: true).map(\.id))
    }

    private var profileChatCount: Int {
        profileStore.currentProfile.map { dataStore.conversationCount(ownedBy: $0.id) } ?? 0
    }

    /// Reads off the main thread: years of chats run to hundreds of megabytes.
    private func importConversations() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .zip]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            importConversations(from: panel.urls)
        }
    }

    private func importConversations(from picked: [URL]) {
        isImporting = true
        importStatus = "Reading your chats…"
        Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) { ChatHistoryImport.read(picked) }.value
            isImporting = false
            if let failure = found.failure {
                importStatus = failure
                return
            }
            let count = dataStore.importConversations(found.chats)
            importStatus = (count == 0
                ? "Nothing new. Every conversation in there is already here."
                : "Imported \(count.formatted()) conversation\(count == 1 ? "" : "s").")
                + (found.unreadable == 0 ? "" : " \(found.unreadable) couldn't be read.")
            // They can be recalled from now on, not from the next launch.
            if count > 0 { await ChatMemoryStore.shared.syncAll(dataStore.conversations) }
        }
    }

    /// The signed-in profile's chats, archived ones too. Every profile's on
    /// this Mac went into the file, so one person's export held another's.
    private func exportAllData() {
        let conversations = dataStore.conversationsForActiveProfile(includeArchived: true).filter { !$0.isTemporary }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [UTType(filenameExtension: "json") ?? .data]
        // Dated, so a second export sits beside the first in the Finder.
        savePanel.nameFieldStringValue = Self.exportFileName(on: Date())

        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            // Encoded after the panel, not before it, and off the main
            // thread: with a long history the panel took seconds to appear.
            Task { @MainActor in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try JSONEncoder().encode(conversations).write(to: url, options: .atomic) }
                }.value
                if case .failure(let error) = result {
                    let alert = NSAlert()
                    alert.messageText = "The export couldn't be saved"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }

    /// "LocalMind Export 2026-03-14.json", dated in the Mac's own time zone.
    nonisolated static func exportFileName(on date: Date, timeZone: TimeZone = .current) -> String {
        "LocalMind Export \(date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())).json"
    }
    
    /// Every chat of the signed-in profile, archived ones too, as a
    /// Markdown file in a new "LocalMind Chats" folder where the user picks.
    /// A folder of its own, so nothing already there is overwritten.
    private func exportMarkdownFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose where to put a “LocalMind Chats” folder with a Markdown file for each chat."
        panel.begin { response in
            guard response == .OK, let parent = panel.url else { return }
            let conversations = dataStore.conversationsForActiveProfile(includeArchived: true).filter { !$0.isTemporary }
                .filter { !$0.messages.isEmpty }
            // Thousands of files: written off the main thread, so the
            // window doesn't stall meanwhile.
            Task { @MainActor in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try Self.writeMarkdownFiles(conversations, into: parent) }
                }.value
                switch result {
                case .success(let folder):
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "The chats couldn't all be exported"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }

    /// Writes a Markdown file per chat into a new "LocalMind Chats" folder
    /// in `parent`, and returns that folder.
    private nonisolated static func writeMarkdownFiles(_ conversations: [Conversation], into parent: URL) throws -> URL {
        let fileManager = FileManager.default
        var folder = parent.appendingPathComponent("LocalMind Chats", isDirectory: true)
        var number = 2
        while fileManager.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("LocalMind Chats \(number)", isDirectory: true)
            number += 1
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = ConversationExport.uniqueFileNames(for: conversations.map(\.title), ext: "md")
        for (conversation, name) in zip(conversations, names) {
            let file = folder.appendingPathComponent(name)
            let text = ConversationExport.markdown(title: conversation.title, messages: conversation.messages)
            try text.write(to: file, atomically: true, encoding: .utf8)
            // Sorted by date in the Finder the way they are in the sidebar.
            try? fileManager.setAttributes([.modificationDate: conversation.updatedAt], ofItemAtPath: file.path)
        }
        return folder
    }

    // MARK: - About Tab

    /// "Version 1.2 (45)", from the app bundle; the tab used to say 1.0
    /// whatever was installed.
    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "1.0"
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty, build != version else {
            return "Version \(version)"
        }
        return "Version \(version) (\(build))"
    }

    private var aboutTab: some View {
        VStack(spacing: AppTheme.Spacing.xl) {
            Spacer()
            Image(systemName: "brain.head.profile")
                .accessibilityHidden(true)
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(AppTheme.Colors.accentGradient)
            VStack(spacing: AppTheme.Spacing.sm) {
                Text("LocalMind")
                    .font(.system(size: 28, weight: .bold, design: .serif))
                Text(Self.versionText)
                    .font(.callout)
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                Text("Your private, local AI productivity assistant.\nYour conversations, documents and memory never leave your Mac.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 350)
            }
            updateControls
            Spacer()
        }
        .padding(AppTheme.Spacing.xl)
    }

    /// The only connection LocalMind makes on its own: a check for a newer
    /// version. PRIVACY.md promises it can be switched off here.
    private var updateControls: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Toggle("Check for updates automatically", isOn: $automaticUpdateChecks)
                .onChange(of: automaticUpdateChecks) { _, enabled in
                    UpdaterService.setAutomaticChecks(enabled)
                }
            Text("Fetches a small file from GitHub listing the latest version. Nothing about you or your Mac is sent.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 350)
            Button("Check for Updates Now") {
                UpdaterService.shared.checkForUpdates()
            }
            .controlSize(.small)
        }
    }
}

struct HotkeyRecorderRow: View {
    @State private var isRecording = false
    @State private var currentDescription: String = HotkeyManager.shared.currentShortcutDescription()
    @State private var refused = HotkeyManager.shared.wasRefused

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row
            if refused {
                Label("\(currentDescription) is taken by macOS or another app. Pick another shortcut.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
            }
        }
    }

    private var row: some View {
        HStack {
            Text("Global Shortcut")
            Spacer()
            if isRecording {
                ShortcutRecorder { keyCode, modifiers in
                    refused = !HotkeyManager.shared.updateHotkey(keyCode: keyCode, modifiers: modifiers)
                    currentDescription = HotkeyManager.shared.currentShortcutDescription()
                    isRecording = false
                }
                .frame(width: 140, height: 22)
            } else {
                Button(currentDescription) { isRecording = true }
                    .buttonStyle(.bordered)
            }
            Button("Reset") {
                refused = !HotkeyManager.shared.resetHotkey()
                currentDescription = HotkeyManager.shared.currentShortcutDescription()
                isRecording = false
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    var onCapture: (UInt32, UInt32) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderHost {
        let host = ShortcutRecorderHost()
        host.onCapture = onCapture
        return host
    }

    func updateNSView(_ nsView: ShortcutRecorderHost, context: Context) {
        nsView.onCapture = onCapture
        DispatchQueue.main.async {
            nsView.window?.makeFirstResponder(nsView.recorder)
        }
    }
}

final class ShortcutRecorderHost: NSView {
    let recorder = ShortcutRecorderView()
    var onCapture: ((UInt32, UInt32) -> Void)? {
        didSet { recorder.onCapture = onCapture }
    }

    init() {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: "Press a shortcut…")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        recorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(recorder)
        recorder.addSubview(label)
        recorder.wantsLayer = true
        recorder.layer?.borderColor = NSColor.controlAccentColor.cgColor
        recorder.layer?.borderWidth = 1
        recorder.layer?.cornerRadius = 4
        NSLayoutConstraint.activate([
            recorder.topAnchor.constraint(equalTo: topAnchor),
            recorder.bottomAnchor.constraint(equalTo: bottomAnchor),
            recorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            recorder.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        label.centerXAnchor.constraint(equalTo: recorder.centerXAnchor).isActive = true
        label.centerYAnchor.constraint(equalTo: recorder.centerYAnchor).isActive = true
    }

    required init?(coder: NSCoder) { nil }
}
